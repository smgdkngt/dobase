# frozen_string_literal: true

# Loads a mail conversation for the detail pane (Tools::MailsController#show and
# Tools::Mails::BoardsController#show). Marks unread messages in the thread read
# and announces the change so other open windows/tiles update too.
module MailConversation
  private

  def load_conversation_detail(message, folder:, from_board: false)
    @selected_message = message
    @current_folder = folder.presence || @mail_account.view_of(message) || "inbox"
    @from_board = from_board
    @custom_folders = @mail_account.custom_folders
    # A discarded draft is out of its conversation: it only shows when it's opened from the trash
    @conversation_messages = message.conversation_without_copies.reject { |m| m.draft? && m.trashed? && m != message }
    @conversation_notes = message.notes.includes(:user).to_a
    status_note = ::Mails::Note.status_note_from(@conversation_notes)
    @conversation_status = ::Mails::Note.resolve_status(status_note) { message.synced_status }
    @conversation_status_stale = ::Mails::Note.status_stale?(status_note, @conversation_messages, account: @mail_account)
    @conversation_labels = message.labels.to_a

    unread = message.conversation.unread.to_a
    # What was unread opens, beside the last message: read now, it would be closed
    @unread_message_ids = unread.map(&:id)
    unread.each(&:mark_as_read!)
    # Read here is read in every window that has this mailbox open
    announce_a_change if unread.any?
    # Read by now, which is what its "Mark unread" button goes by
    @selected_message.reload if unread.any?
  end
end
