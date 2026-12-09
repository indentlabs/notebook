# Notebook.ai for AI assistants: API, MCP server and OAuth

Notebook.ai lets AI assistants (Claude, ChatGPT, Claude Code, ...) read and edit a user's
universes, pages and documents through an [MCP](https://modelcontextprotocol.io) server at
`/mcp`. The same pages are also available as a JSON API under `/api/v1`.

## How people connect

**Claude.ai, Claude Desktop, ChatGPT (one-click connectors).** Add a custom connector with the
URL `https://www.notebook.ai/mcp`. The assistant gets a 401 from `/mcp`, reads
`/.well-known/oauth-protected-resource`, registers itself, and sends the user to
`/oauth/authorize` to sign in and approve. No token copying.

**Claude Code.** Either the same OAuth flow:

    claude mcp add --transport http notebook https://www.notebook.ai/mcp

or a personal access token from Settings > API tokens:

    claude mcp add --transport http notebook https://www.notebook.ai/mcp --header "Authorization: Bearer nbk_..."

Users see and disconnect connected apps, and create and revoke tokens, at `/settings/api-tokens`.

## Pieces

| Piece | Where |
|---|---|
| MCP endpoint (Streamable HTTP, stateless) | `McpController`, `app/mcp/notebook_mcp.rb` |
| MCP tools | `app/mcp/notebook_mcp/*.rb` (read tools always; write tools only with the `write` scope) |
| REST API | `Api::V1::PagesController` (`/api/v1/me`, `content_types`, `schema/:type`, `pages/:type[/:id]`) |
| Saving pages (shared with the editor's autosaves) | `PageWriter` |
| JSON shapes shared by REST and MCP | `ApiPagePresenter`, `DocumentText` (editor HTML <-> plain text) |
| Who's calling | `ApiCredential`: a personal access token (`ApiKey`, `nbk_...`) or an OAuth token (Doorkeeper) |
| OAuth authorization server | Doorkeeper: `config/initializers/doorkeeper.rb`, `app/controllers/oauth/*` |
| Client registration | `OauthClientRegistration`: Dynamic Client Registration (`POST /oauth/register`) and Client ID Metadata Documents |
| Discovery | `OauthMetadataController` (`/.well-known/oauth-protected-resource`, `/.well-known/oauth-authorization-server`) |
| Rate limits | `config/initializers/rack_attack.rb` (per token on `/api` and `/mcp`, per IP on `/oauth/register` and `/oauth/token`) |

## OAuth details that clients depend on

- Authorization code flow only, with PKCE `S256` required. Scopes: `read` (default) and `write`.
  The MCP 401 asks for `read write`.
- Access tokens last an hour; refresh tokens rotate. Tokens, refresh tokens and client secrets are
  stored hashed.
- Redirect URIs must be https, or http on `localhost` / `127.0.0.1` (Claude Code). Loopback
  redirects match on any port (RFC 8252).
- Claude.ai's callback is `https://claude.ai/api/mcp/auth_callback`.
- A `resource` parameter, when sent, must be this site.
- Client metadata documents are fetched over https from public addresses only, without following
  redirects, and refreshed after a day.

## Configuration

- `OAUTH_ISSUER`: the public base URL (e.g. `https://www.notebook.ai`). Defaults to the request's
  host, which is right as long as the proxy passes the original host and `https` scheme.
- `MCP_ALLOWED_HOSTS`: extra host names `/mcp` answers on (comma separated). `notebook.ai`,
  `www.notebook.ai` and Railway's `RAILWAY_PUBLIC_DOMAIN` are always allowed. The MCP SDK rejects
  other `Host` headers to prevent DNS rebinding.

## Testing it by hand

    npx @modelcontextprotocol/inspector

and connect to `http://localhost:3000/mcp`. Loopback hosts are always allowed, so no
`MCP_ALLOWED_HOSTS` setting is needed locally.
