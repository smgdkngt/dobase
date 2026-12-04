# frozen_string_literal: true

class AssignedWork
  GROUPS = %i[overdue today next_7_days later].freeze
  DUE_FILTERS = %w[overdue today week later].freeze
  KINDS = %w[card todo].freeze
  GROUP_LIMIT = 100

  # Boards have no done state: treat a multi-column board's last column (such as
  # the default "Done" column) as finished so completed cards leave My work.
  NOT_LAST_COLUMN_SQL = <<~SQL.squish.freeze
    EXISTS (
      SELECT 1 FROM columns later_columns
      WHERE later_columns.board_id = columns.board_id
        AND (
          later_columns.position > columns.position
          OR (later_columns.position = columns.position AND later_columns.id > columns.id)
        )
    ) OR NOT EXISTS (
      SELECT 1 FROM columns other_columns
      WHERE other_columns.board_id = columns.board_id
        AND other_columns.id != columns.id
    )
  SQL

  Entry = Data.define(:kind, :id, :title, :due_date, :group, :tool, :container, :assignee, :color, :recurrence_rule, :path, :updated_at) do
    def ref = "#{tool.id}/#{id}"
    def overdue?(today) = due_date.present? && due_date < today
    def due_today?(today) = due_date == today
  end

  attr_reader :due, :kind, :today

  def self.overdue_count_for(user, today: Time.zone.today)
    tool_ids = user.accessible_tools.select(:id)

    cards_count = Boards::Card.active.assigned_to(user)
      .joins(column: :board)
      .where(boards: { tool_id: tool_ids })
      .where(NOT_LAST_COLUMN_SQL)
      .where(due_date: ...today)
      .count

    todos_count = Todos::Item.pending.assigned_to(user)
      .joins(:list)
      .where(todo_lists: { tool_id: tool_ids })
      .where(due_date: ...today)
      .count

    cards_count + todos_count
  end

  def initialize(user, due: nil, kind: nil, mine: false, today: Time.zone.today)
    @user = user
    @due = DUE_FILTERS.find { |known| known == due.to_s }
    @kind = KINDS.find { |known| known == kind.to_s }
    @mine = ActiveModel::Type::Boolean.new.cast(mine) == true
    @today = today
    @week_end = today + 7.days
  end

  def mine? = @mine

  def entries
    @entries ||= GROUPS.flat_map { |group| grouped[group] }
  end

  def grouped
    @grouped ||= begin
      buckets = GROUPS.index_with { [] }
      if tools.any?
        items = []
        items.concat(card_entries) if include_kind?("card")
        items.concat(todo_entries) if include_kind?("todo")
        items.each { |entry| buckets[entry.group] << entry }
        buckets.each_value do |list|
          sort_entries!(list)
          list.slice!(GROUP_LIMIT..)
        end
      end
      buckets
    end
  end

  def counts
    @counts ||= begin
      totals = GROUPS.index_with { 0 }
      if tools.any?
        merge_counts(totals, card_group_counts) if include_kind?("card")
        merge_counts(totals, todo_group_counts) if include_kind?("todo")
      end
      totals.merge(total: totals.values.sum)
    end
  end

  def any? = counts[:total].positive?
  def empty? = counts[:total].zero?

  private

  def include_kind?(name) = kind.nil? || kind == name

  def tools
    @tools ||= @user.accessible_tools.includes(:tool_type).index_by(&:id)
  end

  def card_scope
    base = Boards::Card.active.joins(column: :board)
      .where(boards: { tool_id: tools.keys })
      .where(NOT_LAST_COLUMN_SQL)
    scope = mine? ? base.assigned_to(@user) : base.assigned_to(@user).or(base.where.not(due_date: nil))
    apply_due_filter(scope)
  end

  def todo_scope
    base = Todos::Item.pending.joins(:list).where(todo_lists: { tool_id: tools.keys })
    scope = mine? ? base.assigned_to(@user) : base.assigned_to(@user).or(base.where.not(due_date: nil))
    apply_due_filter(scope)
  end

  def card_group_counts
    @card_group_counts ||= group_counts_for(card_scope)
  end

  def todo_group_counts
    @todo_group_counts ||= group_counts_for(todo_scope)
  end

  def card_entries
    scope = card_scope.includes(:column, assigned_user: { avatar_attachment: :blob })
      .select("cards.*, boards.tool_id AS work_tool_id")

    fetch_records(scope, card_group_counts, card_order_sql).map do |card|
      tool = tools[card.work_tool_id]
      Entry.new(
        kind: "card",
        id: card.id,
        title: card.title,
        due_date: card.due_date,
        group: group_for(card.due_date),
        tool: tool,
        container: card.column.name,
        assignee: card.assigned_user,
        color: card.color.presence,
        recurrence_rule: nil,
        path: routes.tool_board_path(tool, card: card.id),
        updated_at: card.updated_at
      )
    end
  end

  def todo_entries
    scope = todo_scope.includes(:list, assigned_user: { avatar_attachment: :blob })
      .select("todo_items.*, todo_lists.tool_id AS work_tool_id")

    fetch_records(scope, todo_group_counts, todo_order_sql).map do |item|
      tool = tools[item.work_tool_id]
      Entry.new(
        kind: "todo",
        id: item.id,
        title: item.title,
        due_date: item.due_date,
        group: group_for(item.due_date),
        tool: tool,
        container: item.list.title,
        assignee: item.assigned_user,
        color: nil,
        recurrence_rule: item.recurrence_rule.presence,
        path: routes.tool_todo_path(tool, item: item.id),
        updated_at: item.updated_at
      )
    end
  end

  def group_counts_for(scope)
    sql = Arel.sql(ActiveRecord::Base.sanitize_sql_array([
      "CASE WHEN due_date IS NULL THEN 'later' " \
      "WHEN due_date < ? THEN 'overdue' " \
      "WHEN due_date = ? THEN 'today' " \
      "WHEN due_date <= ? THEN 'next_7_days' " \
      "ELSE 'later' END",
      @today, @today, @week_end
    ]))
    scope.group(sql).count.transform_keys(&:to_sym)
  end

  def merge_counts(totals, group_counts)
    group_counts.each { |group, count| totals[group] += count if totals.key?(group) }
  end

  def fetch_records(scope, group_counts, order_sql)
    total = group_counts.values.sum
    return [] if total.zero?
    return scope.to_a if total <= GROUP_LIMIT

    GROUPS.flat_map do |group|
      next [] unless group_counts[group].to_i.positive?

      apply_group_filter(scope, group).order(order_sql).limit(GROUP_LIMIT).to_a
    end
  end

  def sort_entries!(list)
    list.sort_by! do |entry|
      [
        entry.due_date.nil? ? 1 : 0,
        entry.due_date || Date.new(9999, 12, 31),
        entry.assignee&.id == @user.id ? 0 : 1,
        -entry.updated_at.to_i,
        entry.title.downcase
      ]
    end
  end

  def card_order_sql
    Arel.sql(ActiveRecord::Base.sanitize_sql_array([
      "CASE WHEN cards.due_date IS NULL THEN 1 ELSE 0 END ASC, cards.due_date ASC, " \
      "CASE WHEN cards.assigned_user_id = ? THEN 0 ELSE 1 END ASC, cards.updated_at DESC, LOWER(cards.title) ASC",
      @user.id
    ]))
  end

  def todo_order_sql
    Arel.sql(ActiveRecord::Base.sanitize_sql_array([
      "CASE WHEN todo_items.due_date IS NULL THEN 1 ELSE 0 END ASC, todo_items.due_date ASC, " \
      "CASE WHEN todo_items.assigned_user_id = ? THEN 0 ELSE 1 END ASC, todo_items.updated_at DESC, LOWER(todo_items.title) ASC",
      @user.id
    ]))
  end

  def apply_due_filter(scope)
    case due
    when "overdue" then scope.where(due_date: ...@today)
    when "today" then scope.where(due_date: ..@today)
    when "week" then scope.where(due_date: ..@week_end)
    when "later" then scope.where("due_date > ? OR due_date IS NULL", @week_end)
    else scope
    end
  end

  def apply_group_filter(scope, group)
    case group
    when :overdue then scope.where(due_date: ...@today)
    when :today then scope.where(due_date: @today)
    when :next_7_days then scope.where(due_date: (@today + 1.day)..@week_end)
    when :later then scope.where("due_date > ? OR due_date IS NULL", @week_end)
    end
  end

  def group_for(due_date)
    return :later if due_date.nil?
    return :overdue if due_date < @today
    return :today if due_date == @today
    return :next_7_days if due_date <= @week_end

    :later
  end

  def routes
    Rails.application.routes.url_helpers
  end
end
