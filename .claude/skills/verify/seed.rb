# frozen_string_literal: true

# The example workspace (Moonshot Snacks) in this checkout's development database:
#   bin/rails runner .claude/skills/verify/seed.rb
# Nothing is fetched from the web, and the mailbox's servers are names that never resolve:
# development doesn't check a mail server's address before connecting to it.
abort "Development only" unless Rails.env.development?

EMAIL = "sophie@moonshot-snacks.com"
PASSWORD = "password123"

if User.exists?(email_address: EMAIL)
  puts "The example workspace is there already"
elsif User.exists?
  abort "This database has other people in it; it is left as it is"
else
  ENV.delete("SEED_DEMO") # it would fetch faces from the web
  load Rails.root.join("db/seeds.rb") unless ToolType.exists?
  sophie = User.create!(first_name: "Sophie", last_name: "Chen", email_address: EMAIL, password: PASSWORD, admin: true)
  Demo::Workspace.new(sophie, teammates: Demo::Workspace.teammates(password: PASSWORD)).build
end

# Only the example's mailbox: someone's own keeps its servers
Mails::Account.where(imap_host: "imap.moonshot-snacks.com").update_all(imap_host: "imap.invalid", smtp_host: "smtp.invalid")
puts "Sign in as #{EMAIL} / #{PASSWORD} (marcus@, priya@ and jake@ have the same password)"
User.find_by!(email_address: EMAIL).accessible_tools.order(:id).each { |tool| puts "  #{tool.name}: /tools/#{tool.id}" }
