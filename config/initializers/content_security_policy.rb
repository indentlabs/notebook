# Be sure to restart your server when you modify this file.

# Application-wide Content-Security-Policy.
# https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Content-Security-Policy
#
# This is a baseline that the site already satisfies, so it can be enforced
# without breaking any page:
#   - object-src 'none':     no <object>/<embed> plugins anywhere.
#   - base-uri 'self':       a page can't repoint its relative URLs elsewhere.
#   - frame-ancestors 'self': same as the X-Frame-Options: SAMEORIGIN header
#                             Rails already sends.
#
# It deliberately sets no script-src yet. Views have many inline <script>
# blocks and inline event handlers, and Alpine.js (loaded from a CDN) needs
# 'unsafe-eval', so a script-src today would either break pages or have to
# allow everything. Tightening it means adding nonces to inline scripts
# (content_security_policy_nonce_generator + javascript_tag nonce: true),
# moving inline handlers into JS, and switching to Alpine's CSP build.
Rails.application.config.content_security_policy do |policy|
  policy.object_src      :none
  policy.base_uri        :self
  policy.frame_ancestors :self
end
