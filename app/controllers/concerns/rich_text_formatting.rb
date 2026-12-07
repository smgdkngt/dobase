# frozen_string_literal: true

module RichTextFormatting
  extend ActiveSupport::Concern

  class InvalidFormatError < StandardError; end

  included do
    rescue_from InvalidFormatError, with: :render_invalid_rich_text_format
  end

  private

  def resolve_rich_text(value, format_value, document: false, table_class: nil)
    return value if format_value.blank?

    case format_value.to_s
    when "html" then value
    when "markdown" then Markdown.to_html(value, document:, table_class:)
    else raise InvalidFormatError, "Invalid format #{format_value.to_s.inspect}; use html or markdown"
    end
  end

  def render_invalid_rich_text_format(error)
    respond_to do |format|
      format.json { render json: { error: error.message }, status: :unprocessable_entity }
      format.any { head :unprocessable_entity }
    end
  end
end
