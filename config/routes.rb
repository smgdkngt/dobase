# frozen_string_literal: true

Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  # PWA
  get "manifest" => "rails/pwa#manifest", as: :pwa_manifest, defaults: { format: :json }
  get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker unless Rails.env.test?
  resource :protocol_link, only: :show, path: "open" # web+dobase:// links, see the manifest
  get "app(/*path)", to: "app_links#show", as: :app_link, format: false # the other way: a page handed to the app

  # Authentication
  resource :session
  resources :sessions, only: :destroy, as: :user_session
  resources :passwords, param: :token
  get "login", to: "sessions#new"
  delete "logout", to: "sessions#destroy"
  get "signup", to: "registrations#new"
  post "signup", to: "registrations#create"
  get "registration/new", to: redirect("/signup")
  get "altcha/challenge", to: "altcha#challenge"

  # A throwaway workspace for visitors of a demo instance (DEMO_MODE=true)
  resource :demo, only: :create
  namespace :demo do
    # Joining a visitor's workspace as one of their teammates, by a link from the banner
    resources :joins, only: %i[show create], param: :token
  end

  scope "login" do
    resource :two_factor_challenge, only: %i[new create], path: "verify"
  end

  resource :profile, only: %i[show edit update destroy] do
    scope module: :profiles do
      resource :deletion, only: :new
      resources :access_tokens, only: %i[create update destroy]
      resource :mcp_access, only: :update
      resource :time_zone, only: :update
      resource :recovery_codes, only: :create
      resource :other_sessions, only: :destroy
      resources :push_subscriptions, only: :destroy
    end
  end
  # MCP for Claude and the dobase CLI (Mcp::Endpoint), and OAuth 2.1 for the clients that connect to it
  match "mcp", to: ->(env) { Mcp::Endpoint.call(env) }, via: %i[get post delete]
  get ".well-known/oauth-protected-resource(/mcp)", to: "oauth/protected_resources#show", format: false
  get ".well-known/oauth-authorization-server", to: "oauth/authorization_servers#show", format: false
  namespace :oauth do
    resources :clients, only: :create, path: "register"
    resource :authorization, only: %i[new create], path: "authorize", path_names: { new: "" }
    resources :tokens, only: :create, path: "token"
    resources :revocations, only: :create, path: "revoke"
    # The device flow, for `dobase login`: the CLI asks for a code, the person confirms it on the device page
    resources :device_authorizations, only: :create, path: "device_authorization"
    resource :device, only: %i[new create], path_names: { new: "" }
  end

  resource :appearance, only: %i[show update]
  # The logo in a theme's colours, as a picture a mail can show: /logos/7aa2f7-1a1b26.png
  resources :logos, only: :show
  resource :two_factor_setup, only: %i[new create destroy]

  namespace :people do
    resources :invitations, only: %i[create update destroy]
    resource :registration, only: :update
  end
  resources :people, only: :index do
    scope module: :people do
      resource :deactivation, only: %i[create destroy]
      resource :two_factor, only: :destroy
    end
  end

  # Notifications
  resources :notifications, only: :index do
    resource :read, only: :create, module: :notifications
  end
  resource :notification_reads, only: :create
  resource :notification_clears, only: :create
  resource :push_subscription, only: %i[create destroy]

  # Every tool you open as a tile, arranged for you (workspace_controller.js), and
  # the arrangement kept for your other browsers
  resource :workspace, only: %i[show update] do
    resource :example, only: :create, module: :workspaces

    resource :hint, only: :destroy, module: :workspaces
  end

  # Sidebar
  resources :sidebar_groups, only: %i[create update destroy] do
    scope module: :sidebar_groups do
      resources :memberships, only: %i[create destroy]
      resource :positions
    end
  end
  resource :sidebar_positions, only: :update

  # Tools
  # Everything you share, searched at once: the command palette asks this as you type
  resource :search, only: :show
  resource :assigned, only: :show, controller: "assigned"
  # What happened in them, by number, for a listener outside the browser (`dobase events`)
  resources :events, only: :index

  namespace :tools do
    resource :trash, only: %i[show destroy]
  end

  resources :tools do
    scope module: :tools do
      resource :restoration, only: :create
      resource :purge, only: :destroy
      resources :collaborators, only: %i[create update destroy] do
        delete :leave, on: :collection
      end

      resource :mute, only: %i[create destroy]
      # Seen as it is now, by someone who has it open as a tile (workspace_controller.js)
      resource :visit, only: :create
      # Something dragged onto the tool in the menu: on to what its kind makes of it (Tools::DropsController)
      resources :drops, only: :create
      # A file of any tool shown in the app: the id is its Active Storage attachment's
      resources :file_previews, only: :show
      # The same file downloaded, with the same check (Tools::FileDownloadsController)
      resources :file_downloads, only: :show

      resource :board, only: :show do
        scope module: :boards do
          resources :columns, only: %i[create update destroy]
          resource :positions, only: :update
          resources :cards, only: %i[show update destroy] do
            scope module: :cards do
              resources :comments, only: %i[show edit create update destroy]
              resources :attachments, only: %i[create destroy]
              resource :archive, only: %i[create destroy]
              resource :position, only: :update
            end
          end
        end
      end

      resource :files, only: :show, controller: "files" do
        scope module: :files do
          resources :folders, only: %i[create update destroy] do
            scope module: :folders do
              resource :download, only: :show
              resource :share, only: %i[show create update destroy]
              resource :restoration, only: :create
              resource :purge, only: :destroy
            end
          end
          resources :items, only: %i[show update destroy] do
            scope module: :items do
              resource :download, only: :show
              resource :share, only: %i[show create update destroy]
              resource :restoration, only: :create
              resource :purge, only: :destroy
            end
          end
          resources :uploads, only: :create
          resource :pane, only: :show
          resource :download, only: :create
          resource :deletion, only: :create
          resource :restoration, only: :create
          resource :trash, only: %i[show destroy]
        end
      end

      resource :chat, only: :show do
        scope module: :chats do
          resources :messages, only: %i[index show edit create update destroy] do
            scope module: :messages do
              resources :reactions, only: %i[create destroy], param: :emoji
            end
          end
          resource :read, only: :create
        end
      end

      resource :docs, only: :show, controller: "docs" do
        scope module: :docs do
          resources :documents, only: %i[show edit create update destroy] do
            scope module: :documents do
              resources :mentions, only: :create
              resource :restoration, only: :create
              resource :purge, only: :destroy
              resource :append, only: :create
              resource :replacement, only: :create
            end
          end
          resource :trash, only: %i[show destroy]
        end
      end

      resource :mails_board, only: :show, path: "mails/board", controller: "mails/boards"

      resources :mails, only: %i[index show new create destroy]

      resources :mail_drafts, only: %i[create update], path: "mails/drafts", controller: "mails/drafts" do
        resources :attachments, only: :create, controller: "mails/draft_attachments"
      end

      resource :mails_account, only: %i[new create update], path: "mails/account", controller: "mails/accounts"

      # Mail state controllers (RESTful)
      scope module: :mails do
        resource :sync, only: %i[show create], controller: "syncs"
        resource :bulk, only: :create, controller: "bulk_actions"
        # What was just archived, trashed or moved, back where it was (Mails::Undo)
        resource :undo, only: :create, controller: "undos"
        resource :folder, only: :create, controller: "folders"
        resource :folder_rename, only: :create, controller: "folder_renames"
        resource :folder_deletion, only: :destroy, controller: "folder_deletions"
        delete "trash", to: "trashes#destroy_all", as: :empty_trash
      end

      resources :mails, only: [] do
        scope module: :mails do
          resource :read, only: %i[create destroy]
          resource :star, only: %i[create destroy]
          resource :archive, only: %i[create destroy]
          resource :trash, only: %i[create destroy]
          resource :junk, only: %i[create destroy]
          resource :move, only: :create
          resource :trusted_sender, only: %i[create destroy]
          resource :body, only: :show
          resource :quote, only: :show
          resource :print, only: :show
          resource :original, only: :show
          # Mail that is being sent, taken back before it went out: a draft again
          resource :sending, only: :destroy
          resources :notes, only: %i[index create destroy]
          resources :labels, only: %i[create destroy], param: :name, constraints: { name: %r{[^/]+} }, format: false
          resource :board_move, only: :create
        end
      end

      resources :mails_contacts, only: %i[index update destroy], controller: "mails/contacts"

      resource :room, only: :show do
        scope module: :rooms do
          resources :tokens, only: :create
          resource :activity, only: %i[create update destroy]
        end
      end

      resource :todo, only: :show do
        scope module: :todos do
          resources :lists, only: %i[create update destroy]
          resource :positions, only: :update
          resources :items, only: %i[show update destroy] do
            scope module: :items do
              resources :comments, only: %i[show edit create update destroy]
              resources :attachments, only: %i[create destroy]
              resource :completion, only: %i[create destroy]
              resource :position, only: :update
            end
          end
        end
      end

      resource :calendar, only: :show do
        scope module: :calendars do
          resource :account, only: %i[new create edit update]
          resource :sync, only: %i[show create]
          resources :events, only: %i[show new create edit update destroy]
          resources :invites, only: %i[create destroy]
          resources :invite_acceptances, only: :destroy
        end
      end
      resources :invitations, only: :destroy do
        resource :resend, only: :create, module: :invitations
      end
    end
  end

  # Columns (nested under tools for card creation)
  resources :columns, only: [] do
    scope module: :columns do
      resources :cards, only: :create
      resource :positions, only: :update
    end
  end

  # Todo lists (nested under tools for item creation)
  resources :todo_lists, only: [] do
    scope module: :todo_lists do
      resources :items, only: :create
      resource :positions, only: :update
    end
  end


  # Public sharing
  scope :s do
    resources :shares, only: :show, param: :token, path: "", controller: "tools/files/shares" do
      scope module: "tools/files/shares" do
        resource :download, only: :show
        resource :unlock, only: :create
        resources :files, only: :show do
          resource :download, only: :show, module: :files
        end
      end
    end
  end

  get "invitations/:token/accept", to: "invitation_acceptances#show", as: :invitation_acceptance
  post "invitations/:token/accept", to: "invitation_acceptances#create"
  delete "invitations/:token/accept", to: "invitation_acceptances#destroy"

  root "dashboard#index"
end
