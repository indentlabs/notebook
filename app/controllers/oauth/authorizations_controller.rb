module Oauth
  # Doorkeeper's consent screen (/oauth/authorize), plus client metadata document support.
  class AuthorizationsController < Doorkeeper::AuthorizationsController
    include ClientMetadataLookup

    layout 'application'
  end
end
