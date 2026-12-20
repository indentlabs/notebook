require 'test_helper'

class McpServerTest < ActionDispatch::IntegrationTest
  setup do
    @user     = users(:one)
    @writer   = @user.api_keys.create!(name: 'Claude', scopes: 'read write').plaintext_token
    @reader   = @user.api_keys.create!(name: 'Reader').plaintext_token
    @universe = Universe.create!(user: @user, name: 'Eldoria', privacy: 'private')
    @rpc_id   = 0
  end

  def rpc(method, params = {}, token: @writer)
    @rpc_id += 1
    post '/mcp',
         params:  { jsonrpc: '2.0', id: @rpc_id, method: method, params: params }.to_json,
         headers: {
           'Authorization'        => "Bearer #{token}",
           'Content-Type'         => 'application/json',
           'Accept'               => 'application/json, text/event-stream',
           'MCP-Protocol-Version' => '2025-06-18'
         }
    body = response.body
    body = body.lines.grep(/\Adata: /).last.to_s.sub('data: ', '') if response.media_type == 'text/event-stream'
    JSON.parse(body)
  end

  def call_tool(name, token: @writer, **arguments)
    result = rpc('tools/call', { name: name, arguments: arguments }, token: token)
    assert_nil result['error'], "JSON-RPC error: #{result['error'].inspect}"
    result['result']
  end

  def tool_json(name, token: @writer, **arguments)
    result = call_tool(name, token: token, **arguments)
    refute result['isError'], "#{name} failed: #{result.dig('content', 0, 'text')}"
    JSON.parse(result.dig('content', 0, 'text'))
  end

  test "rejects requests without a valid token" do
    post '/mcp', params: { jsonrpc: '2.0', id: 1, method: 'tools/list' }.to_json,
                 headers: { 'Content-Type' => 'application/json' }

    assert_response :unauthorized
    assert_match(/\ABearer /, response.headers['WWW-Authenticate'])
  end

  test "initialize works" do
    result = rpc('initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'test', version: '1' } })

    assert_response :success
    assert_equal 'notebook-ai', result.dig('result', 'serverInfo', 'name')
  end

  test "a write token lists read and write tools, a read token only read tools" do
    names = rpc('tools/list')['result']['tools'].map { |t| t['name'] }
    assert_includes names, 'get_page'
    assert_includes names, 'create_page'
    assert_includes names, 'update_document'

    read_names = rpc('tools/list', {}, token: @reader)['result']['tools'].map { |t| t['name'] }
    assert_includes read_names, 'get_universe_overview'
    refute_includes read_names, 'create_page'
  end

  test "create, read, update and find a page" do
    created = tool_json('create_page', type: 'Character', name: 'Mira Voss', universe_id: @universe.id, fields: { 'Role' => 'Smuggler' })
    assert_equal 'Character', created['type']

    location = Location.create!(user: @user, name: 'Port Kessel', universe: @universe)
    link_label = PageWriter.new(Character.find(created['id']), user: @user).fields.detect { |f| f.field_type == 'link' }.label
    tool_json('update_page', type: 'Character', id: created['id'], fields: { link_label => ["Location-#{location.id}"] })

    page = tool_json('get_page', type: 'Character', id: created['id'])
    values = page['categories'].flat_map { |c| c['fields'] }
    assert_equal 'Smuggler', values.detect { |f| f['label'] == 'Role' }['value']
    assert_equal [{ 'code' => "Location-#{location.id}", 'name' => 'Port Kessel' }], values.detect { |f| f['label'] == link_label }['value']

    overview = tool_json('get_universe_overview', universe_id: @universe.id)
    assert_equal ['Mira Voss'], overview['pages']['Character'].map { |p| p['name'] }
    assert_equal ['Port Kessel'], overview['pages']['Location'].map { |p| p['name'] }

    found = tool_json('search', query: 'kessel')
    assert_includes found['results'].map { |r| r['name'] }, 'Port Kessel'
  end

  test "mistakes come back as tool errors the assistant can read" do
    result = call_tool('get_page', type: 'Dragon', id: 1)
    assert result['isError']
    assert_match(/Unknown page type/, result.dig('content', 0, 'text'))

    character = Character.create!(user: @user, name: 'Mira Voss')
    result = call_tool('update_page', type: 'Character', id: character.id, fields: { 'Favourite colour' => 'Blue' })
    assert result['isError']
    assert_match(/no field called/, result.dig('content', 0, 'text'))
  end

  test "can't see other people's private pages" do
    secret = Character.create!(user: users(:two), name: 'Secret', privacy: 'private')

    result = call_tool('get_page', type: 'Character', id: secret.id)
    assert result['isError']
    refute_includes result.dig('content', 0, 'text'), 'Secret'
  end

  test "a read-only token can't call write tools" do
    result = rpc('tools/call', { name: 'create_page', arguments: { type: 'Character', name: 'Nope' } }, token: @reader)

    assert(result['error'] || result.dig('result', 'isError'))
    assert_nil Character.find_by(name: 'Nope')
  end

  test "documents: create, append, read back as text" do
    created = tool_json('create_document', title: 'Chapter 1', text: "# The Docks\n\nMira waited.\n\nThe ship <was> late.", universe_id: @universe.id)
    document = Document.find(created['id'])
    assert_equal @user, document.user
    assert_includes document.body, '<h1>The Docks</h1>'
    assert_includes document.body, '&lt;was&gt;'

    tool_json('update_document', id: document.id, append_text: 'Then it arrived.')

    read = tool_json('get_document', id: document.id)
    assert_equal "# The Docks\n\nMira waited.\n\nThe ship <was> late.\n\nThen it arrived.", read['text']
    assert_nil read['next_offset']
  end

  test "can't edit someone else's document" do
    theirs = Document.create!(user: users(:two), title: 'Theirs', body: '<p>Hi</p>', privacy: 'public')

    result = call_tool('update_document', id: theirs.id, append_text: 'Mine now')
    assert result['isError']
    assert_equal '<p>Hi</p>', theirs.reload.body
  end

  test "a universe-limited token can't reach other universes" do
    elsewhere = Universe.create!(user: @user, name: 'Elsewhere', privacy: 'private')
    outside   = Character.create!(user: @user, name: 'Outside', universe: elsewhere)
    token     = @user.api_keys.create!(name: 'Eldoria only', scopes: 'read write', universe_scope: @universe.id.to_s).plaintext_token

    universes = tool_json('list_universes', token: token)
    assert_equal [@universe.id], universes['universes'].map { |u| u['id'] }

    assert call_tool('get_page', token: token, type: 'Character', id: outside.id)['isError']
    assert call_tool('create_page', token: token, type: 'Character', name: 'Stray', universe_id: elsewhere.id)['isError']
    assert call_tool('create_page', token: token, type: 'Character', name: 'Loose')['isError']
    refute call_tool('create_page', token: token, type: 'Character', name: 'Welcome', universe_id: @universe.id)['isError']

    @user.update!(selected_billing_plan_id: 4) # Premium, which creating universes needs
    created = tool_json('create_page', token: token, type: 'Universe', name: 'New world')
    refute call_tool('create_page', token: token, type: 'Character', name: 'Settler', universe_id: created['id'])['isError']
    assert call_tool('get_page', token: token, type: 'Character', id: outside.id)['isError']
  end

  test "there is no delete tool" do
    names = rpc('tools/list')['result']['tools'].map { |t| t['name'] }
    refute names.any? { |n| n.start_with?('delete') }
  end

  test "tool calls are logged in the activity log" do
    api_key = @user.api_keys.find_by(name: 'Claude')

    tool_json('create_page', type: 'Character', name: 'Mira Voss', universe_id: @universe.id)

    activity = api_key.api_activities.last
    assert_equal 'create_page', activity.action
    assert_equal 'Mira Voss', activity.subject_name
  end

  test "offers starter prompts that fill in the user's choices" do
    names = rpc('prompts/list')['result']['prompts'].map { |p| p['name'] }
    assert_equal NotebookMcp.prompts.map(&:name_value), names
    assert_includes names, 'continuity_check'

    prompt = rpc('prompts/get', { name: 'continuity_check', arguments: { universe: 'Eldoria' } })['result']
    text = prompt['messages'].first.dig('content', 'text')
    assert_includes text, '"Eldoria"'
    assert_includes text, 'wait for my OK'

    read_only = rpc('prompts/get', { name: 'interview_character', arguments: { character: 'Mira' } }, token: @reader)['result']
    assert_includes read_only['messages'].first.dig('content', 'text'), 'view only'
  end

  test "completes prompt arguments with names this connection can see" do
    Universe.create!(user: @user, name: 'Elsewhere', privacy: 'private')
    token = @user.api_keys.create!(name: 'Eldoria only', universe_scope: @universe.id.to_s).plaintext_token

    result = rpc('completion/complete', { ref: { type: 'ref/prompt', name: 'catch_me_up' }, argument: { name: 'universe', value: 'el' } }, token: token)
    assert_equal ['Eldoria'], result.dig('result', 'completion', 'values')
  end

  test "counts requests and changes, and stops at the daily limits with a clear message" do
    api_key = @user.api_keys.find_by(name: 'Claude')
    tool_json('create_page', type: 'Character', name: 'Mira Voss', universe_id: @universe.id)
    usage = ApiUsageDay.find_by(connection_key: "key:#{api_key.id}")
    assert_equal 1, usage.requests
    assert_equal 1, usage.writes

    usage.update!(writes: ApiUsageDay::DAILY_WRITES)
    result = call_tool('create_page', type: 'Character', name: 'One too many')
    assert result['isError']
    assert_match(/daily limit for changes/, result.dig('content', 0, 'text'))
    refute call_tool('list_universes')['isError'], 'reading still works'

    usage.update!(requests: ApiUsageDay::DAILY_REQUESTS)
    result = rpc('tools/list')
    assert_response :too_many_requests
    assert response.headers['Retry-After'].to_i.positive?
    assert_match(/daily limit/, result.dig('error', 'message'))
  end
end
