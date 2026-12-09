# The Notebook.ai MCP server, served at /mcp (see McpController). It lets AI assistants such
# as Claude and ChatGPT read and edit a user's worldbuilding pages and documents.
module NotebookMcp
  READ_TOOLS = %w[
    WhoAmI ListUniverses GetUniverseOverview ListPages GetPage GetPageSchema Search
    ListDocuments GetDocument
  ].freeze

  WRITE_TOOLS = %w[
    CreatePage UpdatePage CreateDocument UpdateDocument
  ].freeze

  INSTRUCTIONS = <<~TEXT.freeze
    Notebook.ai is a worldbuilding notebook. A user's universes contain pages of many types
    (Character, Location, Item, Creature, Religion, ...) and documents (manuscripts, notes).

    - Start with get_universe_overview to see everything in a universe, or search to find pages by name.
    - Pages have fields grouped in categories. Each user customizes their own fields, so call
      get_page_schema before creating or editing a page type you haven't seen, and set fields by label.
    - Link fields hold page codes like "Location-12"; tag fields hold a list of tags.
    - Only change what the user asked you to change. Pages and documents are the user's creative work.
    - This connection may be limited to some universes, or to viewing only (see whoami). Pages can't be
      deleted through this connection; the user can delete them on the website.
  TEXT

  module_function

  def tools_for(credential)
    names = READ_TOOLS + (credential.allows?(:write) ? WRITE_TOOLS : [])
    names.map { |name| const_get(name) }
  end

  def server(credential)
    MCP::Server.new(
      name:           'notebook-ai',
      title:          'Notebook.ai',
      version:        '1.0.0',
      website_url:    'https://www.notebook.ai',
      instructions:   INSTRUCTIONS,
      tools:          tools_for(credential),
      server_context: { credential: credential }
    )
  end
end
