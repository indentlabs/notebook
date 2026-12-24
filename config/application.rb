require_relative 'boot'

require 'rails/all'

DEVELOPMENT_RAILS_GROUPS = 'web,worker'
if ENV['RAILS_GROUPS'].blank?
  ENV['RAILS_GROUPS'] = DEVELOPMENT_RAILS_GROUPS
  warn "RAILS_GROUPS is unset; defaulting to #{DEVELOPMENT_RAILS_GROUPS}"
elsif ENV['RAILS_GROUPS'] == 'assets'
  puts "RAILS_GROUPS is set to assets (building assets)"
elsif ENV['RAILS_GROUPS'] != DEVELOPMENT_RAILS_GROUPS
  warn "RAILS_GROUPS is set to #{ENV['RAILS_GROUPS']} instead of #{DEVELOPMENT_RAILS_GROUPS}"
end

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

# will_paginate and Kaminari (pulled in by rails_admin and thredded) both define
# `.page` on ActiveRecord, and will_paginate's wins. Its relations have no `.per`,
# which crashed every RailsAdmin list page (e.g. the redirect after deleting a
# record). Give Kaminari its own method name; rails_admin and thredded both call
# it through Kaminari.config.page_method_name. Kaminari bakes the name into each
# model as the class is defined, so this has to run before any model loads.
Kaminari.configure do |config|
  config.page_method_name = :kaminari_page
end

module Notebook
  class Application < Rails::Application
    # Models are grouped into subfolders (app/models/page_types, app/models/users,
    # ...) that are not namespaces, so each subfolder is its own root, as is
    # app/services/sync. Other app/services subfolders (api, autocomplete,
    # documents, wordsmith) are real namespaces and must not be roots.
    # Zeitwerk only eager loads the roots listed in eager_load_paths, so list
    # these there too: production loads every class at boot.
    grouped_dirs = Dir[Rails.root.join('app', 'models', '{*/}')] + [Rails.root.join('app', 'services', 'sync').to_s]
    config.autoload_paths += grouped_dirs
    config.eager_load_paths += grouped_dirs
    
    # Ensure authorizers are properly loaded
    config.eager_load_paths += Dir[Rails.root.join('app', 'authorizers')]
    
    config.i18n.load_path += Dir[Rails.root.join('config', 'locales', '**', '*.{rb,yml}')]

    # Framework defaults are Rails 6.1's (which includes the Zeitwerk
    # autoloader), except for the settings in config/new_framework_defaults_6_1.rb
    # that are held at their old values until each one can be switched and
    # checked on its own.
    config.load_defaults 6.1
    require_relative 'new_framework_defaults_6_1'

    # Settings in config/environments/* take precedence over those specified here.
    # Application configuration can go into files in config/initializers
    # -- all .rb files in that directory are automatically loaded after loading
    # the framework and any gems in your application.

    config.active_job.queue_adapter = :sidekiq

    config.after_initialize do
      if ENV["MIGRATION_DATABASE_URL"].present?
        puts "Connecting to migration database"
        ActiveRecord::Base.establish_connection(ENV["MIGRATION_DATABASE_URL"])
      end
    end
  end
end
