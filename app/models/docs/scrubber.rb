# frozen_string_literal: true

module Docs
  # Scrubber for document rich text only. Keeps the global ActionText allowlist
  # untouched for chat, comments, and descriptions while letting documents keep
  # tables and task lists.
  class Scrubber < Rails::HTML::PermitScrubber
    SANITIZER = Rails::HTML5::SafeListSanitizer.new
    PRUNED_TAGS = %w[ script style title head noscript template ].freeze
    TABLE_TAGS = %w[ table thead tbody tr th td ].freeze
    TABLE_CELL_TAGS = %w[ th td ].freeze
    TABLE_CELL_ATTRIBUTES = %w[ colspan rowspan ].freeze
    TASK_TAGS = %w[ label input ].freeze
    CHECKBOX_ATTRIBUTES = %w[ type checked ].freeze
    DOCUMENT_ONLY_ATTRIBUTES = %w[ colspan rowspan data-type data-checked type checked disabled ].freeze

    def self.sanitize(html, disable_checkboxes: false)
      SANITIZER.sanitize(html.to_s, scrubber: new(disable_checkboxes:)).to_str
    end

    def initialize(disable_checkboxes: false)
      super()
      @disable_checkboxes = disable_checkboxes
      self.tags = (
        SANITIZER.class.allowed_tags.to_a +
        [ ActionText::Attachment.tag_name, "figure", "figcaption" ] +
        TABLE_TAGS +
        TASK_TAGS
      ).uniq
      self.attributes = (
        SANITIZER.class.allowed_attributes.to_a +
        ActionText::Attachment::ATTRIBUTES +
        DOCUMENT_ONLY_ATTRIBUTES
      ).uniq
    end

    def scrub(node)
      if node.element? && PRUNED_TAGS.include?(node.name)
        node.remove
        return Loofah::Scrubber::STOP
      end

      super
    end

    protected

    def allowed_node?(node)
      return false unless super
      return node["type"] == "checkbox" && inside_task_item?(node) if node.name == "input"

      true
    end

    def scrub_attributes(node)
      super

      if node.name == "input"
        node.attribute_nodes.each do |attr|
          attr.remove unless CHECKBOX_ATTRIBUTES.include?(attr.name)
        end
        node["disabled"] = "disabled" if @disable_checkboxes
        return
      end

      node.remove_attribute("type")
      node.remove_attribute("checked")
      node.remove_attribute("disabled")

      TABLE_CELL_ATTRIBUTES.each do |attr|
        if !TABLE_CELL_TAGS.include?(node.name) || !node[attr].to_s.match?(/\A[1-9]\d*\z/)
          node.remove_attribute(attr)
        end
      end

      scrub_task_attributes(node)
    end

    private

    def scrub_task_attributes(node)
      if node.name == "ul" && node["data-type"] == "taskList"
        node.remove_attribute("data-checked")
      elsif task_item?(node)
        node.remove_attribute("data-checked") unless %w[ true false ].include?(node["data-checked"])
      else
        node.remove_attribute("data-type")
        node.remove_attribute("data-checked")
      end
    end

    def inside_task_item?(node)
      parent = node.parent
      return true if task_item?(parent)

      parent&.element? && parent.name == "label" && task_item?(parent.parent)
    end

    def task_item?(node)
      node&.element? && node.name == "li" && node["data-type"] == "taskItem"
    end
  end
end
