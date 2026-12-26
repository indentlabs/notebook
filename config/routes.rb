# rubocop:disable LineLength
Rails.application.routes.draw do
  # OAuth sign-in for MCP clients (Claude, ChatGPT, ...): see config/initializers/doorkeeper.rb
  use_doorkeeper do
    controllers authorizations: 'oauth/authorizations', tokens: 'oauth/tokens'
    skip_controllers :applications, :authorized_applications
  end
  post '/oauth/register', to: 'oauth/registrations#create', as: :oauth_registration
  get  '/.well-known/oauth-protected-resource(/*resource_path)', to: 'oauth_metadata#protected_resource', as: :oauth_protected_resource_metadata, format: false
  get  '/.well-known/oauth-authorization-server(/*issuer_path)',  to: 'oauth_metadata#authorization_server', as: :oauth_authorization_server_metadata, format: false
  get  '/.well-known/assetlinks.json', to: 'app_links#android', as: :android_asset_links, format: false
  # Add password route for devise registrations
  devise_scope :user do
    get 'users/password', to: 'registrations#password', as: 'user_password_edit'
  end
  get 'styleguide/tailwind'
  
  # API routes from master
  namespace :api do
    namespace :v1 do
      post 'gallery_images/sort'
      put 'content/sort', to: 'content#sort'
      get 'categories/suggest/:content_type', to: 'attribute_categories#suggest'
      get 'categories/:id/edit', to: 'attribute_categories#edit'
      get 'fields/suggest/:content_type/:category', to: 'attribute_fields#suggest'
      get 'fields/:id/edit', to: 'attribute_fields#edit'
    end
  end
  default_url_options :host => "notebook.ai"

  scope :ai, path: '/ai' do
    scope :basil do
      # Meta pages
      get '/help/rate',        to: 'basil#help_rate',  as: :basil_rating_queue
      get '/stats',            to: 'basil#stats',      as: :basil_stats
      get '/stats/:page_type', to: 'basil#page_stats', as: :basil_page_stats
      # get '/about',            to: 'basil#about'

      # Admin pages
      get '/review',        to: 'basil#review'

      # API endpoints
      post   '/complete/:jobid', to: 'basil#complete_commission'
      post   '/feedback/:jobid', to: 'basil#feedback', as: :basil_feedback
      post   '/:id/save',        to: 'basil#save',     as: :basil_save
      delete '/:id/delete',      to: 'basil#delete',   as: :basil_delete
      delete '/:id/cancel',      to: 'basil#cancel',   as: :basil_cancel
      get    '/commission/:jobid', to: 'basil#commission_info', as: :basil_commission_info
      patch  '/commission/:id',    to: 'basil#update_commission', as: :basil_commission_update

      # Landing pages
      get  '/jam',               to: 'basil#jam',        as: :basil_jam
      #post '/jam',               to: 'basil#queue_jam_job', as: :basil_jam_submit

      # Standard generation flow for users
      get  '/',                  to: 'basil#index',      as: :basil
      get  '/:content_type',     to: 'basil#index',      as: :basil_content_index
      get  '/:content_type/:id', to: 'basil#content',    as: :basil_content
      post '/:content_type/:id', to: 'basil#commission', as: :basil_commission
    end

    scope :talk do
      get '/',                      to: 'conversation#character_index',   as: :conversation
      get '/to/:character_id',      to: 'conversation#character_landing', as: :talk
      post '/export/:character_id', to: 'conversation#export',            as: :export_character
    end
  end

  # Temporary landing path for jams (nice URL)
  get '/jam', to: 'basil#jam', as: :jam

  scope :stream, path: '/stream', as: :stream do
    get '/',         to: 'stream#index'
    get 'world',     to: 'stream#global'
    get 'community', to: 'stream#community'
  end
  resources :page_collections, path: '/collections' do
    get '/submissions', to: 'page_collection_submissions#index', as: 'pending_submissions'
    get '/explore',     to: 'page_collections#explore',          on: :collection
    Rails.application.config.content_types[:all].each do |content_type|
      get content_type.name.downcase.pluralize.to_sym, on: :member
    end
    get 'follow',   on: :member
    get 'unfollow', on: :member
    get 'report',   on: :member
    get 'rss',      on: :member, defaults: { format: 'rss' }
    get 'feed',     on: :member, to: 'page_collections#rss', defaults: { format: 'rss' }, as: 'feed'
    get 'pages',    on: :member, to: 'page_collections#pages', defaults: { format: 'json' }

    get 'by/:user_id', to: 'page_collections#by_user', as: :submissions_by_user
    
    # Editor picks management
    get 'editor_picks', to: 'page_collection_editor_picks#index', as: 'manage_editor_picks'
    resources :editor_picks, controller: 'page_collection_editor_picks', except: [:show, :edit]
  end
  resources :page_collection_submissions, only: [:create, :destroy] do
    get 'approve', on: :member
    get 'pass',    on: :member
  end

  get 'notice_dismissal/dismiss'
  resources :notifications
  # TODO this should probably be a POST or something
  get '/mark_all_read', to: 'notifications#mark_all_read'
  resources :share_comments

  get 'customization/content_types'
  resources :api_tokens, only: [:index, :create, :destroy], path: 'settings/api-tokens' do
    delete 'apps/:id', on: :collection, action: :disconnect_app, as: :disconnect_app
  end
  post 'customization/toggle_content_type'

  # User-centric stuff
  devise_for :users, :controllers => { registrations: 'registrations', sessions: 'sessions', confirmations: 'confirmations' }
  # Set the account's time zone from the device it's used on. Must come before resources :users,
  # whose PATCH /users/:id would otherwise take this path as the id of a user.
  patch 'users/update_timezone', to: 'users#update_timezone'
  resources :users do
    devise_scope :user do
      get 'preferences',  to: 'registrations#preferences'
      get 'more_actions', to: 'registrations#more_actions'
    end

    get 'followers', on: :member
    get 'following', on: :member

    # Timeline isn't in content_types[:all] but needs a user route for favorite_page_type badges.
    # Defined before the loop to ensure route helper is available early during boot.
    get :timelines, on: :member

    # get :characters, on: :member <...etc...>
    Rails.application.config.content_types[:all].each do |content_type|
      get content_type.name.downcase.pluralize.to_sym, on: :member
      # todo page tags here
    end

    resources :content_page_shares, path: 'shares' do
      get 'follow',   on: :member
      get 'unfollow', on: :member
      get 'report',   on: :member
    end
  end
  resources :user_followings, only: [:create, :destroy]
  resources :user_blockings, only: [:create, :destroy]

  # Username URL aliases
  get '/@:username', to: 'users#show', as: :profile_by_username
  get '/@:username/followers', to: 'users#followers'
  get '/@:username/following', to: 'users#following'
  get '/@:username/tag/:tag_slug', to: 'users#tag', as: :user_tag
  
  # ID-based alternative routes for users without usernames
  get '/users/:id/tag/:tag_slug', to: 'users#tag', as: :user_id_tag

  scope '/analysis' do
    get '/', to: 'document_analyses#landing', as: :landing_path
    get '/hub', to: 'document_analyses#hub', as: :analysis_hub
  end

  # Word lookups for the Wordsmith panel in the document editor
  get '/wordsmith/lookup', to: 'wordsmith#lookup', as: :wordsmith_lookup
  post   '/wordsmith/sounds',      to: 'wordsmith#sounds',  as: :wordsmith_sounds
  post   '/wordsmith/watch_words', to: 'wordsmith#watch',   as: :wordsmith_watch_words
  delete '/wordsmith/watch_words', to: 'wordsmith#unwatch'

  resources :documents do
    # Document Analysis routes
    get '/analysis/',            to: 'document_analyses#show',        on: :member      
    get '/analysis/readability', to: 'document_analyses#readability', on: :member
    get '/analysis/style',       to: 'document_analyses#style',       on: :member
    get '/analysis/sentiment',   to: 'document_analyses#sentiment',   on: :member
    get  '/plaintext',           to: 'documents#plaintext',               on: :member
    get  '/printable',           to: 'documents#printable',               on: :member
    get  '/queue_analysis',      to: 'documents#queue_analysis',          on: :member

    # Password protection. The unlock route is strict about its path so that nothing
    # can reach it without matching the limits in config/initializers/rack_attack.rb.
    patch  '/password',          to: 'document_passwords#update',         on: :member
    delete '/password',          to: 'document_passwords#destroy',        on: :member
    post   '/unlock',            to: 'document_passwords#unlock',         on: :member, format: false, constraints: { id: /\d+/ }

    resources :document_revisions, path: 'revisions', on: :member, only: [:index, :show, :destroy] do
      get 'current_diff', on: :collection
      member do
        get 'diff'
        post 'restore'
      end
    end

    get '/tagged/:slug', action: :index, on: :collection, as: :page_tag

    post :toggle_favorite, on: :member
    post :toggle_archive, on: :member

    # todo these routes don't belong here and make for awfully weird urls (/documents/:analysis_id/destroy, etc)
    get  '/destroy_analysis', to: 'documents#destroy_analysis',        on: :member

    post '/link_entity',         to: 'documents#link_entity',          on: :collection
    # deprecated route:
    get  '/destroy_entity',   to: 'documents#destroy_document_entity', on: :member
    # new route:
    get  '/unlink/:page_type/:page_id', to: 'documents#unlink_entity', on: :member
    # API route for unlinking by document_entity ID:
    delete '/unlink_entity/:entity_id', to: 'documents#unlink_entity_by_id', on: :member
  end
  resources :folders, only: [:create, :update, :destroy, :show]

  resources :books do
    member do
      post :toggle_archive
      post :toggle_favorite
      post :add_document
      post :create_document
      delete :remove_document
      post :sort_document
    end
  end

  scope '/my' do
    get '/dashboard',       to: 'main#dashboard', as: :dashboard
    get '/content',         to: redirect('/my/dashboard')
    get '/content/recent',  to: 'main#recent_content', as: :recent_content
    get '/content/deleted', to: 'content#deleted', as: :recently_deleted_content
    get '/prompts',         to: 'main#prompts', as: :prompts

    resources :writing_goals, path: 'writing-goals', only: [:index, :new, :create, :edit, :update, :destroy] do
      collection do
        get :history
      end
      member do
        post :complete
        post :activate
        post :archive
      end
    end

    get 'writing-activity', to: 'writing_activity#index', as: :writing_activity
    resources :word_count_updates, only: [:index, :create, :update, :destroy]

    get '/multiverse',      to: 'universes#hub', as: :multiverse

    get '/scratchpad',      to: 'main#notes', as: :notes

    get 'tag/remove',         to: 'page_tags#remove'
    get 'tag/remove_all',     to: 'page_tags#remove_all'
    # post 'tag/:slug/update',  to: 'page_tags#update',  as: :update_tag
    post '/tag/:tag/rename', to: 'page_tags#rename', as: :rename_tag
    delete 'tag/:id/destroy', to: 'page_tags#destroy', as: :destroy_specific_tag

    # Legacy route: left intact so /my/documents/X URLs continue to work for everyone's bookmarks
    resources :documents


    get '/referrals',          to: 'data#referrals', as: :referrals

    # Billing
    scope '/billing' do
      #get '/',             to: 'subscriptions#show', as: :billing
      get '/subscription',       to: 'subscriptions#new', as: :subscription
      get '/history',            to: 'subscriptions#history', as: :billing_history

      # Plan changes and card removal only happen on POST/DELETE (from button_to
      # forms, with the form's authenticity token). The GET routes just show a
      # confirmation page, so old links and bookmarks still land somewhere useful.
      get  '/to/:stripe_plan_id', to: 'subscriptions#confirm_change', as: :confirm_change_subscription
      post '/to/:stripe_plan_id', to: 'subscriptions#change',         as: :change_subscription

      get '/information',        to: 'subscriptions#information',        as: :payment_info
      post '/information',       to: 'subscriptions#information_change', as: :process_payment_info

      get    '/payment_method/delete', to: 'subscriptions#confirm_delete_payment_method', as: :confirm_delete_payment_method
      delete '/payment_method',        to: 'subscriptions#delete_payment_method',         as: :delete_payment_method

      # Promotional codes & sharing
      post '/redeem',    to: 'subscriptions#redeem_code'
      get '/gift/:code', to: 'subscriptions#redeem', as: :gift_code

      # Prepaying for subscriptions
      get '/prepay',                    to: 'subscriptions#prepay', as: :prepay
      get '/prepay/paid',               to: 'subscriptions#prepay_paid'
      get '/prepay_redirect_to_paypal', to: 'subscriptions#prepay_redirect_to_paypal', as: :prepay_paypal_gateway
    end

    scope '/data' do
      get '/',              to: 'data#index',     as: :data_vault
      get '/usage',         to: 'data#usage'
      get '/tags',          to: 'data#tags'
      get '/recyclebin',    to: 'data#recyclebin'
      get '/archive',       to: 'data#archive'
      get '/documents',     to: 'data#documents', as: :data_documents
      get '/uploads',       to: 'data#uploads'
      get '/discussions',   to: 'data#discussions'
      get '/collaboration', to: 'data#collaboration'
      get '/green',         to: 'data#green'
      get '/achievements',  to: 'data#achievements', as: :achievements
      scope 'yearly' do
        get '/',      to: 'data#yearly_index',   as: :year_in_review
        get '/:year', to: 'data#review_year',    as: :review_year
      end

      scope 'export' do
        get '/', to: 'export#index', as: :notebook_export
    
        get '/outline',       to: 'export#outline',       as: :notebook_outline
        get '/markdown',      to: 'export#markdown',      as: :notebook_markdown
        get '/notebook.json', to: 'export#notebook_json', as: :notebook_json
        get '/notebook.xml',  to: 'export#notebook_xml',  as: :notebook_xml
        get '/notebook.yml',  to: 'export#notebook_yml',  as: :notebook_yml
        get '/:model.csv',    to: 'export#csv',           as: :notebook_csv
      end
    end
  end
  delete 'delete_my_account', to: 'users#delete_my_account'
  delete 'contributor/:id/remove', to: 'contributors#destroy', as: :remove_contributor
  post 'universes/:universe_id/contributors', to: 'contributors#create', as: :universe_contributors
  post 'contributor/:id/resend', to: 'contributors#resend', as: :resend_contributor_invite
  # The token rides in the query string: it's base64 and can contain slashes
  get  'universe_invite',        to: 'contributor_invites#show',   as: :contributor_invite
  post 'universe_invite/accept', to: 'contributor_invites#accept', as: :accept_contributor_invite
  get '/unsubscribe/emails/:code', to: 'emails#one_click_unsubscribe'

  get '/universes/:id/contents', to: 'main#table_of_contents', as: :universe_contents

  get '/paper', to: redirect('https://www.notebook-paper.com')

  # Help Center - Public routes
  get '/help', to: 'help#index', as: :help_center
  get '/help/your-first-universe', to: 'help#your_first_universe', as: :help_your_first_universe
  get '/help/page-visualization', to: 'help#page_visualization', as: :help_page_visualization
  get '/help/document-analysis', to: 'help#document_analysis', as: :help_document_analysis
  get '/help/organizing-with-tags', to: 'help#organizing_with_tags', as: :help_organizing_with_tags
  get '/help/page-templates', to: 'help#page_templates', as: :help_page_templates
  get '/help/organizing-with-universes', to: 'help#organizing_with_universes', as: :help_organizing_with_universes
  get '/help/premium-features', to: 'help#premium_features', as: :help_premium_features
  get '/help/free-features', to: 'help#free_features', as: :help_free_features
  get '/help/your-account', to: 'help#your_account', as: :help_your_account
  get '/help/your-data', to: 'help#your_data', as: :help_your_data
  get '/help/email-confirmation', to: 'help#email_confirmation', as: :help_email_confirmation
  get '/help/troubleshooting', to: 'help#troubleshooting', as: :help_troubleshooting
  get '/help/community-guidelines', to: 'help#community_guidelines', as: :help_community_guidelines

  # Main pages
  root to: 'main#index'

  # Info pages
  scope '/about' do
    get '/paper',       to: 'main#paper',       as: :green_paper
    get '/privacy',     to: 'main#privacyinfo', as: :privacy_policy
    get '/billing/faq', to: 'subscriptions#faq', as: :billing_faq
  end

  # Landing pages
  scope '/for' do
    get '/writers',     to: 'main#for_writers',     as: :writers_landing
    get '/roleplayers', to: 'main#for_roleplayers', as: :roleplayers_landing
    get '/ai',          to: 'main#for_ai_assistants', as: :ai_assistants_landing
  end

  # Public reference for the API, OAuth and MCP server (see docs/mcp.md)
  get '/developers', to: 'main#developers', as: :developers

  # Public, anonymous community-wide writing stats
  get '/community', to: 'community#index', as: :community

  # Lab apps
  scope '/lab' do
    # Navigator
    get 'navigator', to: 'navigator#index'

    # Pinboard
    get 'pinboard',  to: 'lab#pinboard'

    get 'dice', to: 'lab#dice'
    get 'crossword', to: 'lab#crossword'
  end

  # Sessions
  get '/login',  to: 'sessions#new', as: :login
  post '/login', to: 'sessions#create', as: :login_process
  get '/logout', to: 'sessions#destroy', as: :logout

  # Planning
  scope '/plan' do
    # Core content types
    resources :universes do
      # get :characters, on: :member <...etc...>
      Rails.application.config.content_types[:all_non_universe].each do |content_type|
        get content_type.name.downcase.pluralize.to_sym, on: :member
      end
      get :timelines, on: :member

      get  :changelog,       on: :member
      # Redirect old gallery URLs to the show page with #gallery hash
      get  :gallery,         on: :member, to: redirect { |params, req| "/plan/universes/#{params[:id]}#gallery" }
      post :toggle_archive,  on: :member
      post :toggle_favorite, on: :member
      get '/tagged/:slug', action: :index, on: :collection, as: :page_tag
    end
    Rails.application.config.content_types[:all_non_universe].each do |content_type|
      # Skip Timeline since it has its own explicit routes below
      next if content_type.name == 'Timeline'

      # resources :characters do
      resources content_type.name.downcase.pluralize.to_sym do

        # Browsable pages
        # Redirect old gallery URLs to the show page with #gallery hash
        get  :gallery,         on: :member, to: redirect { |params, req|
          resource_type = req.path.split('/')[2]  # /plan/characters/123/gallery -> "characters"
          "/plan/#{resource_type}/#{params[:id]}#gallery"
        }
        get  :references,      on: :member
        get  :changelog,       on: :member
        get '/tagged/:slug',   on: :collection, action: :index, as: :page_tag

        # API endpoints
        post :toggle_archive,  on: :member
        post :toggle_favorite, on: :member
        # Already have these routes above, no need to duplicate
      end
    end
    resources :timelines, only: [:index, :show, :new, :update, :edit, :destroy] do
      get '/tagged/:slug', action: :index, on: :collection, as: :page_tag
      get 'tag_suggestions', to: 'timelines#tag_suggestions', on: :member
      # The image gallery: a full page without JavaScript, the editor's Images window body over XHR
      get :gallery, on: :member
      # The editor's cover slot, re-fetched after the Images window closes
      get :cover, on: :member
      post :toggle_archive, on: :member
      post :toggle_favorite, on: :member
    end
    resources :timeline_events, only: [:create, :update, :destroy] do
      post 'link',              to: 'timeline_events#link_entity',    on: :member
      post 'unlink/:entity_id', to: 'timeline_events#unlink_entity',  on: :member, as: :unlink_entity
      post 'tags',              to: 'timeline_events#add_tag',        on: :member, as: :add_tag
      # tag_name may contain dots (e.g. "v1.0"); without the constraint the
      # router would treat everything after the last dot as a format extension.
      delete 'tags/:tag_name',  to: 'timeline_events#remove_tag',     on: :member, as: :remove_tag, constraints: { tag_name: /[^\/]+/ }
    end

    # Content attributes
    resources :attribute_categories, only: [:create, :update, :destroy, :edit] do
      get :suggest, on: :collection
    end
    resources :attribute_fields,     only: [:create, :update, :destroy, :edit] do
      get :suggest, on: :collection
    end

    # Image handling
    delete '/delete/image/:id', to: 'image_upload#delete', as: :image_deletion
    patch  '/image_uploads/:id', to: 'image_upload#update', as: :image_upload
    post   '/image_uploads',     to: 'image_upload#create', as: :image_uploads
    post '/toggle_image_pin', to: 'content#toggle_image_pin', as: :toggle_image_pin

    # Attributes
    get ':content_type/attributes', to: 'content#attributes', as: :attribute_customization
    get ':content_type/template/export', to: 'content#export_template', as: :export_template
    delete ':content_type/template/reset', to: 'content#reset_template', as: :reset_template
  end

  # For non-API API endpoints
  scope :internal do
    patch '/link_field_update/:field_id',     to: 'content#link_field_update',     as: :link_field_update
    patch '/name_field_update/:field_id',     to: 'content#name_field_update',     as: :name_field_update
    patch '/text_field_update/:field_id',     to: 'content#text_field_update',     as: :text_field_update
    patch '/tags_field_update/:field_id',     to: 'content#tags_field_update',     as: :tags_field_update
    patch '/universe_field_update/:field_id', to: 'content#universe_field_update', as: :universe_field_update
    patch '/sort/categories',                 to: 'attribute_categories#sort',     as: :sort_categories_internal
    patch '/sort/fields',                     to: 'attribute_fields#sort',         as: :sort_fields_internal
    patch '/reorder/timeline_events',         to: 'timeline_events#reorder',       as: :reorder_timeline_events_internal
  end

  get 'search/', to: 'search#results'
  get 'search/autocomplete', to: 'search#autocomplete'

  authenticate :user, lambda { |u| u.site_administrator? || Rails.env.development? } do
    scope 'admin' do
      get '/hub',                  to: 'admin#hub', as: :admin_hub
      get '/stats',                to: 'admin#dashboard', as: :admin_dashboard
      get '/content_type/:type',   to: 'admin#content_type', as: :admin_content_type
      get '/attributes',           to: 'admin#attributes', as: :admin_attributes
      get '/masquerade/:user_id',  to: 'admin#masquerade', as: :masquerade
      get '/unsubscribe',          to: 'admin#unsubscribe', as: :mass_unsubscribe
      get '/images',               to: 'admin#images', as: :image_audit
      get '/promos',               to: 'admin#promos', as: :admin_promos
      get '/shares/reported',             to: 'admin#reported_shares', as: :admin_reported_shares
      delete '/shares/:id',               to: 'admin#destroy_share', as: :admin_destroy_share
      delete '/users/:id',                to: 'admin#destroy_user', as: :admin_destroy_user
      post '/shares/:id/dismiss_reports', to: 'admin#dismiss_share_reports', as: :admin_dismiss_share_reports
      get '/churn',                to: 'admin#churn', as: :admin_churn
      get '/hatewatch/:matchlist', to: 'admin#hate'
      get '/spamwatch',            to: 'admin#spam'
      get '/notifications',        to: 'admin#notifications'
      get '/notifications/:reference_code', to: 'admin#notification_reference', as: :admin_notification_reference
      post '/perform_unsubscribe', to: 'admin#perform_unsubscribe', as: :perform_unsubscribe
    end
    mount RailsAdmin::Engine => '/admin', as: 'rails_admin'
  end

  # Moderation hub for forum moderators
  authenticate :user, lambda { |u| u.forum_moderator? || Rails.env.development? } do
    scope 'moderation' do
      get '/', to: 'moderation#hub', as: :moderation_hub
    end
  end

  # Browse global content routes
  scope '/browse' do
    get '/tag/:tag_slug', to: 'browse#tag', as: :browse_tag
  end

  # Fancy shmancy informative pages
  scope '/worldbuilding' do
    Rails.application.config.content_types[:all].each do |content_type|
      get content_type.name.downcase.pluralize, to: "information##{content_type.name.downcase.pluralize}", as: "#{content_type.name.downcase}_worldbuilding_info"
    end
  end

  # Writing tools info pages (separate from worldbuilding content types)
  scope '/writing' do
    get 'books', to: 'information#books', as: 'book_worldbuilding_info'
    get 'documents', to: 'information#documents', as: 'document_worldbuilding_info'
    get 'timelines', to: 'information#timelines', as: 'timeline_worldbuilding_info'
  end

  scope '/scene/:scene_id' do
    get 'editor', to: 'write#editor'
  end

  # MCP server for AI assistants (Claude, ChatGPT, ...); see McpController
  match '/mcp', to: 'mcp#handle', via: [:get, :post, :delete], as: :mcp

  # API Endpoints
  # The 2020 API docs described the retired application-integration flow; /developers replaces them
  get '/platform', to: redirect('/developers')
  namespace :api do
    resources :application_integrations, path: :applications, as: :applications do
      get '/authorize',    action: :authorize,    on: :member
    end

    scope '/authorizations' do
      post '/create', to: 'integration_authorizations#create', as: :integration_authorizations
    end
      
    get '/',             to: redirect('/developers')
    get '/docs',         to: redirect('/developers'), as: :documentation
    # get '/applications', to: 'api_docs#applications'
    get '/approvals',    to: 'api_docs#approvals'
    get '/integrations', to: 'api_docs#integrations'
    get '/pricing',      to: 'api_docs#pricing'
    
    scope 'docs' do
      get '/',           to: redirect('/developers')
      get '/references', to: redirect('/developers#rest')
    end

    # API requests we don't want to officially make public -- free to break!
    namespace :internal do
      get '/:page_type/:page_id/name',            to: 'api#name_lookup'
    end

    namespace :v1 do
      scope '/categories' do
        get '/suggest/:entity_type',              to: 'attribute_categories#suggest'
      end
      scope '/fields' do
        get '/suggest/:entity_type/:category',    to: 'attribute_fields#suggest'
        get '/:id/edit',                         to: 'attributes#field_edit'
      end
      scope '/categories' do
        get '/suggest/:entity_type',              to: 'attribute_categories#suggest'
        get '/:id/edit',                         to: 'attributes#category_edit'
      end
      scope '/content' do
        put '/sort',                             to: 'attributes#sort'
      end
      scope '/answers' do
        get '/suggest/:entity_type/:field_label', to: 'attributes#suggest'
      end
      
      # Page name lookup
      get '/page_name', to: 'page_names#show'

      # Reading and writing pages with a personal access token (see Api::V1::PagesController)
      get    '/me',                         to: 'pages#me'
      patch  '/me',                         to: 'pages#update_me'
      get    '/content_types',              to: 'pages#content_types'
      get    '/schema/:content_type',       to: 'pages#schema'
      get    '/pages/:content_type',        to: 'pages#index'
      post   '/pages/:content_type',        to: 'pages#create'
      get    '/pages/:content_type/:id',    to: 'pages#show'
      patch  '/pages/:content_type/:id',    to: 'pages#update'
      delete '/pages/:content_type/:id',    to: 'pages#destroy'
      get    '/pages/:content_type/:id/changes', to: 'page_changes#index'
      get    '/templates/:content_type/reset',   to: 'templates#reset_impact'
      get    '/notifications',                   to: 'notifications#index'
      post   '/notifications/read_all',          to: 'notifications#read_all'
      post   '/notifications/:id/read',          to: 'notifications#read'
      post   '/templates/:content_type/reset',   to: 'templates#reset'

      # Offline sync for the mobile app (see Api::V1::SyncController, docs/mobile_sync.md)
      get    '/sync/pull',                  to: 'sync#pull'
      post   '/sync/push',                  to: 'sync#push'
      post   '/images',                     to: 'images#create'
      get    '/documents/:document_id/revisions',     to: 'document_revisions#index'
      get    '/documents/:document_id/revisions/:id', to: 'document_revisions#show'
      delete '/documents/:document_id/revisions/:id', to: 'document_revisions#destroy'
      # Document passwords (mobile app)
      patch  '/documents/:document_id/password',      to: 'document_passwords#update'
      delete '/documents/:document_id/password',      to: 'document_passwords#destroy'
      get    '/premium',                              to: 'premium#show'
      post   '/premium/redeem',                       to: 'premium#redeem'
      post   '/premium/refresh',                      to: 'premium#refresh'

      # Universe collaboration (mobile app)
      get    '/collaboration',                         to: 'collaboration#index'
      post   '/universes/:universe_id/contributors',   to: 'collaboration#create'
      post   '/contributors/:id/resend',               to: 'collaboration#resend'
      delete '/contributors/:id',                      to: 'collaboration#destroy'
      get    '/universe_invite',                       to: 'collaboration#show_invite'
      post   '/universe_invite/accept',                to: 'collaboration#accept_invite'

      # Public profiles, the Stream and page collections, for the mobile app (docs/community_api.md)
      scope '/community', module: 'community', as: 'community' do
        get    '/users/:id',                        to: 'users#show'
        get    '/users/:id/pages',                  to: 'users#pages'
        get    '/users/:id/activity',               to: 'users#activity'
        get    '/users/:id/followers',              to: 'users#followers'
        get    '/users/:id/following',              to: 'users#following'
        get    '/users/:id/tags/:slug',             to: 'users#tag'
        post   '/users/:id/follow',                 to: 'users#follow'
        delete '/users/:id/follow',                 to: 'users#unfollow'
        post   '/users/:id/block',                  to: 'users#block'
        delete '/users/:id/block',                  to: 'users#unblock'
        get    '/pages/:type/:id',                  to: 'users#page'

        get    '/stream',                           to: 'stream#index'
        get    '/shares/:id',                       to: 'stream#show'
        post   '/shares',                           to: 'stream#create'
        patch  '/shares/:id',                       to: 'stream#update'
        delete '/shares/:id',                       to: 'stream#destroy'
        post   '/shares/:id/follow',                to: 'stream#follow'
        delete '/shares/:id/follow',                to: 'stream#unfollow'
        post   '/shares/:id/report',                to: 'stream#report'
        post   '/shares/:id/comments',              to: 'stream#comment'
        patch  '/comments/:id',                     to: 'stream#update_comment'
        delete '/comments/:id',                     to: 'stream#destroy_comment'

        get    '/collections',                      to: 'collections#index'
        post   '/collections',                      to: 'collections#create'
        get    '/collections/:id',                  to: 'collections#show'
        patch  '/collections/:id',                  to: 'collections#update'
        delete '/collections/:id',                  to: 'collections#destroy'
        post   '/collections/:id/follow',           to: 'collections#follow'
        delete '/collections/:id/follow',           to: 'collections#unfollow'
        post   '/collections/:id/report',           to: 'collections#report'
        get    '/collections/:id/submissions',      to: 'collections#submissions'
        post   '/collections/:id/submissions',      to: 'collections#create_submission'
        post   '/submissions/:id/approve',          to: 'collections#approve'
        post   '/submissions/:id/pass',             to: 'collections#pass'
        delete '/submissions/:id',                  to: 'collections#destroy_submission'
        post   '/collections/:id/editor_picks',     to: 'collections#add_pick'
        patch  '/collections/:id/editor_picks/:submission_id', to: 'collections#move_pick'
        delete '/collections/:id/editor_picks/:submission_id', to: 'collections#remove_pick'
      end

      # The forums, for the mobile app (see Api::V1::Forums, docs/forum_api.md)
      scope '/forum', module: 'forums', as: 'forum' do
        get    '/me',                          to: 'me#show'
        patch  '/settings',                    to: 'me#update_settings'
        get    '/guidelines',                  to: 'me#guidelines'
        post   '/guidelines/accept',           to: 'me#accept_guidelines'
        get    '/boards',                      to: 'boards#index'
        get    '/boards/:board_id/topics',     to: 'topics#index'
        post   '/boards/:board_id/topics',     to: 'topics#create'
        get    '/topics/unread',               to: 'topics#unread'
        get    '/topics/followed',             to: 'topics#followed'
        get    '/search',                      to: 'topics#search'
        get    '/topics/:id',                  to: 'topics#show'
        patch  '/topics/:id',                  to: 'topics#update'
        delete '/topics/:id',                  to: 'topics#destroy'
        post   '/topics/:id/follow',           to: 'topics#follow'
        delete '/topics/:id/follow',           to: 'topics#unfollow'
        post   '/topics/:id/read',             to: 'topics#mark_read'
        post   '/topics/:id/save_to_document', to: 'topics#save_to_document'
        post   '/topics/:topic_id/posts',      to: 'posts#create'
        get    '/posts/:id',                   to: 'posts#show'
        patch  '/posts/:id',                   to: 'posts#update'
        delete '/posts/:id',                   to: 'posts#destroy'
        post   '/posts/:id/report',            to: 'posts#report'
        post   '/preview',                     to: 'posts#preview'
        get    '/conversations',               to: 'conversations#index'
        post   '/conversations',               to: 'conversations#create'
        get    '/conversations/:id',           to: 'conversations#show'
        post   '/conversations/:id/posts',     to: 'conversations#reply'
        patch  '/messages/:id',                to: 'conversations#update_message'
        delete '/messages/:id',                to: 'conversations#destroy_message'
        post   '/messages/:id/report',         to: 'conversations#report_message'
        get    '/users',                       to: 'users#index'
        get    '/blocked',                     to: 'users#blocked'
        post   '/users/:id/block',             to: 'users#block'
        delete '/users/:id/block',             to: 'users#unblock'
        post   '/devices',                     to: 'devices#create'
        delete '/devices',                     to: 'devices#destroy'
      end

      # Content index path
      Rails.application.config.content_types[:all].each do |content_type|
        get "#{content_type.name.downcase.pluralize}", to: "api##{content_type.name.downcase.pluralize}"
      end
      get :timelines, to: "api#timelines"

      # Content show paths
      Rails.application.config.content_types[:all].each do |content_type|
        get "#{content_type.name.downcase}/:id", to: "api##{content_type.name.downcase}"
      end
      get "timeline/:id", to: "api#timeline"
    end
  end

  scope '/generate' do
    # General information

    # Character information
    scope '/character' do
      get '/age',               to: 'characters_generator#age'
      get '/bodytype',          to: 'characters_generator#bodytype'
      get '/eyecolor',          to: 'characters_generator#eyecolor'
      get '/facial-hair',       to: 'characters_generator#facialhair'
      get '/haircolor',         to: 'characters_generator#haircolor'
      get '/hairstyle',         to: 'characters_generator#hairstyle'
      get '/height',            to: 'characters_generator#height'
      get '/identifying-mark',  to: 'characters_generator#identifyingmark'
      get '/name',              to: 'characters_generator#name'
      get '/race',              to: 'characters_generator#race'
      get '/skintone',          to: 'characters_generator#skintone'
      get '/weight',            to: 'characters_generator#weight'
    end

    # Location information
    scope '/location' do
      get '/name',              to: 'locations_generator#name'
    end

    # Equipment location
    scope '/equipment' do
      scope '/weapon' do
        get '/',                to: 'equipment_generator#weapon'

        get '/axe',             to: 'equipment_generator#weapon_axe'
        get '/bow',             to: 'equipment_generator#weapon_bow'
        get '/club',            to: 'equipment_generator#weapon_club'
        get '/fist',            to: 'equipment_generator#weapon_fist'
        get '/flexible',        to: 'equipment_generator#weapon_flexible'
        # TODO: /gun
        get '/polearm',         to: 'equipment_generator#weapon_polearm'
        get '/shortsword',      to: 'equipment_generator#weapon_shortsword'
        get '/sword',           to: 'equipment_generator#weapon_sword'
        get '/thrown',          to: 'equipment_generator#weapon_thrown'
      end

      scope '/armor' do
        get '/',                to: 'equipment_generator#armor'

        get '/shield',          to: 'equipment_generator#armor_shield'
      end
    end
  end

  # get '/forum', to: 'emergency#temporarily_disabled'
  # get '/forum/:wildcard', to: 'emergency#temporarily_disabled'
  # get '/forum/:wildcard/:another', to: 'emergency#temporarily_disabled'
  mount Thredded::Engine,    at: '/forum',                           as: :thredded
  get '/topic/:slug',        to: 'thredded_proxy#topic',             as: :topic
  get '/plaintext/:slug',    to: 'thredded_proxy#view_as_plaintext', as: :plaintext_topic
  get '/irc_log/:slug',      to: 'thredded_proxy#view_as_irc_log',   as: :irc_log_topic
  get '/save/:slug',         to: 'thredded_proxy#save_to_document',  as: :documentize_topic

  mount StripeEvent::Engine, at: '/webhooks/stripe'
  post '/webhooks/revenuecat', to: 'webhooks/revenue_cat#create'

  # Sidekiq Web UI with authentication for v7+
  require 'sidekiq/web'
  
  # Use Devise authentication constraint
  Sidekiq::Web.use Rack::Auth::Basic do |username, password|
    # Protect with simple authentication until we can fix proper user-based auth
    # This is a temporary solution until we update the authentication to use ActiveSupport::SecurityUtils
    # With no credentials configured, nobody gets in
    next false if ENV['SIDEKIQ_USERNAME'].blank? || ENV['SIDEKIQ_PASSWORD'].blank?

    ActiveSupport::SecurityUtils.secure_compare(::Digest::SHA256.hexdigest(username), ::Digest::SHA256.hexdigest(ENV['SIDEKIQ_USERNAME'])) &
    ActiveSupport::SecurityUtils.secure_compare(::Digest::SHA256.hexdigest(password), ::Digest::SHA256.hexdigest(ENV['SIDEKIQ_PASSWORD']))
  end unless Rails.env.development?

  mount Sidekiq::Web => '/sidekiq'

  # Promos and other temporary pages
  get '/redeem/infostack', to: 'main#infostack'
  get '/redeem/sascon',    to: 'main#sascon'
  # Where gift links for prepaid Premium used to point, for the ones already sent to people
  get '/redeem/:code', to: redirect { |params, request|
    path = "/my/billing/gift/#{ERB::Util.url_encode(params[:code])}"
    request.query_string.present? ? "#{path}?#{request.query_string}" : path
  }
end
