# The Notebook.ai MCP server, served at /mcp (see McpController). It lets AI assistants such
# as Claude and ChatGPT read and edit a user's worldbuilding pages and documents.
module NotebookMcp
  READ_TOOLS = %w[
    WhoAmI ListUniverses GetUniverseOverview ListPages GetPage GetPageSchema Search
    ListDocuments GetDocument
  ].freeze

  WRITE_TOOLS = %w[
    CreatePage UpdatePage DeletePage CreateDocument UpdateDocument
  ].freeze

  INSTRUCTIONS = <<~TEXT.freeze
    Notebook.ai is a worldbuilding notebook. A user's universes contain pages of many types
    (Character, Location, Item, Creature, Religion, ...) and documents (manuscripts, notes).

    - Start with get_universe_overview to see everything in a universe, or search to find pages by name.
    - Pages have fields grouped in categories. Each user customizes their own fields, so call
      get_page_schema before creating or editing a page type you haven't seen, and set fields by label.
    - Link fields hold page codes like "Location-12"; tag fields hold a list of tags.
    - Only change what the user asked you to change. Pages and documents are the user's creative work.
  TEXT

  module_function

  def tools_for(api_key)
    names = READ_TOOLS + (api_key.allows?(:write) ? WRITE_TOOLS : [])
    names.map { |name| const_get(name) }
  end

  def server(user:, api_key:)
    MCP::Server.new(
      name:           'notebook-ai',
      title:          'Notebook.ai',
      version:        '1.0.0',
      website_url:    'https://www.notebook.ai',
      instructions:   INSTRUCTIONS,
      tools:          tools_for(api_key),
      server_context: { user_id: user.id, api_key_id: api_key.id }
    )
  end
end
