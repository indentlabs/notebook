module Oauth
  # Doorkeeper's token endpoint (/oauth/token), plus client metadata document support.
  class TokensController < Doorkeeper::TokensController
    include ClientMetadataLookup
  end
end
