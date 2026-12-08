# frozen_string_literal: true

module Tools
  module Docs
    class DocumentsController < ApplicationController
      include ToolScoped
      include DocumentEditing

      # Opening the editor takes the document's lock, which only the browser editor keeps alive.
      allow_access_tokens only: %i[show create update destroy]
      LIST_SAYS_JUST_NOW = 1.minute
      before_action :set_document, only: %i[show edit update destroy]
      before_action :refuse_while_someone_else_is_editing, only: %i[update destroy]
      before_action :check_if_updated_at, only: :update

      def show
        respond_to do |format|
          format.html do
            if params[:download].present?
              send_data @document.to_standalone_html { |attachment| helpers.file_download_url(@tool, attachment) },
                filename: @document.export_filename("html"),
                type: "text/html; charset=utf-8",
                disposition: "attachment"
            else
              # Someone else with the editor open; your own editor in another tab is nobody else
              @editing_user = @document.locked_by if @document.locked? && @document.locked_by_id != current_user.id
              @presence_context = "document:#{@document.id}"
              # A token fetching the document is not its owner having read it
              unless access_token_request?
                ::Docs::Read.record(current_user, @document)
                current_user.read_notifications_about!(records: [ @document ], urls: [ tool_docs_document_path(@tool, @document) ])
              end
              load_the_list
            end
          end
          format.md do
            send_data @document.to_markdown,
              filename: @document.export_filename("md"),
              type: "text/markdown; charset=utf-8",
              disposition: params[:download].present? ? "attachment" : "inline"
          end
          format.json { @changed = ::Docs::Read.changed_ids(current_user, [ @document ]) }
        end
      end

      # Everyone may open the editor at once: the text is a shared copy that
      # merges what people type (see DocumentSyncChannel). Having it open is
      # recorded from there, for the documents list and the API to read.
      def edit
        @presence_context = "document:#{@document.id}"
        ::Docs::Read.record(current_user, @document)
        current_user.read_notifications_about!(records: [ @document ], urls: [ tool_docs_document_path(@tool, @document) ])
      end

      def create
        @document = @tool.documents.build(
          title: _("Untitled"),
          created_by: current_user,
          updated_by: current_user,
          last_edited_at: Time.current
        )
        # The browser starts from an untitled, empty document; API clients can send a title and content.
        @document.assign_attributes(create_document_params)

        respond_to do |format|
          if @document.save
            notify_document_created
            format.html { redirect_to edit_tool_docs_document_path(@tool, @document) }
            format.json { render :show, status: :created }
          else
            format.html { redirect_to tool_docs_path(@tool), alert: _("Could not create document.") }
            format.json { render json: { errors: @document.errors.full_messages }, status: :unprocessable_entity }
          end
        end
      end

      def update
        @document.assign_attributes(document_params)
        # A save of what is there already (an editor opened and left alone,
        # a second page sending what the first one saved) is nobody's edit
        return respond_unchanged unless @document.edited?

        news_for_the_list = shows_in_the_list?
        @document.updated_by = current_user
        @document.last_edited_at = Time.current

        respond_to do |format|
          if @document.save
            # A write from outside the editor replaces the text, so the copy the
            # editors share has to start again from it — otherwise the next
            # keystroke in an open editor would put the old text straight back.
            # An editor that is open (the token's own, which doesn't stop the
            # write) is told, and opens the document again with this text.
            finish_document_write
            announce_no_change unless news_for_the_list
            format.html { redirect_to edit_tool_docs_document_path(@tool, @document) }
            format.json { render :show }
          else
            format.html { render :edit, status: :unprocessable_entity }
            format.json { render json: { errors: @document.errors.full_messages }, status: :unprocessable_entity }
          end
        end
      end

      def destroy
        @document.trash!

        respond_to do |format|
          format.html do
            offer_undo(tool_docs_document_restoration_path(@tool, @document), method: :post)
            redirect_to tool_docs_path(@tool), notice: _("Document moved to trash.")
          end
          format.json { head :no_content }
        end
      end

      private

      def shows_in_the_list?
        @document.title_changed? || @document.updated_by_id != current_user.id || @document.edited_at < LIST_SAYS_JUST_NOW.ago
      end

      def respond_unchanged
        announce_no_change
        respond_to do |format|
          format.html { redirect_to edit_tool_docs_document_path(@tool, @document) }
          format.json { render :show }
        end
      end

      def load_the_list
        scope = @tool.documents.active
        @documents = scope.includes(:updated_by, :locked_by).ordered.limit(Tools::DocsController::PER_PAGE).to_a
        @changed = ::Docs::Read.changed_ids(current_user, @documents)
        @more_documents = scope.count > Tools::DocsController::PER_PAGE
      end

      def set_document
        @document = @tool.documents.active.find(params[:id])
      end

      # Browser sessions save the collaborative Yjs editor itself, so only token
      # requests count as external writes on DocumentsController.
      def enforce_external_edit_guards?
        access_token_request?
      end

      def create_document_params
        permitted = params.fetch(:docs_document, {}).permit(:title, :content, :content_format)
        resolve_document_content(permitted)
      end

      def document_params
        permitted = params.require(:docs_document).permit(:title, :content, :content_format)
        resolve_document_content(permitted)
      end

      def resolve_document_content(permitted)
        format_value = permitted.delete(:content_format).presence || params[:content_format]
        permitted[:content] = resolve_rich_text(permitted[:content], format_value, document: true) if permitted.key?(:content)
        permitted
      end

      def notify_document_created
        recipients = @tool.notifiable_users.where.not(id: current_user.id)
        return if recipients.none?

        DocumentCreatedNotifier.with(document: @document, creator: current_user, tool: @tool).deliver(recipients)
        recipients.each(&:prune_notifications!)
      end
    end
  end
end
