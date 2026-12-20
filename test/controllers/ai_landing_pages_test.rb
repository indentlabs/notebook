require 'test_helper'

# Public pages that explain connecting AI assistants (for writers) and the API/MCP server (for developers)
class AiLandingPagesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "the writers' page shows the MCP address and the permission choices" do
    get ai_assistants_landing_path

    assert_response :success
    assert_select '#mcp-address', text: 'http://www.example.com/mcp'
    assert_includes response.body, 'View only'
    assert_includes response.body, 'Nothing gets deleted'
    assert_includes response.body, 'Check a universe for contradictions'
  end

  test "the developer page lists every MCP tool from the server itself" do
    get developers_path

    assert_response :success
    (NotebookMcp::READ_TOOLS + NotebookMcp::WRITE_TOOLS).each do |name|
      assert_select '#mcp-tools code', text: NotebookMcp.const_get(name).tool_name
    end
    assert_select '#rest-endpoints code', text: 'GET /api/v1/me'
    assert_select '#mcp-prompts', text: /continuity_check/
    assert_includes response.body, '10,000'
  end

  test "both pages work signed in" do
    sign_in users(:one)

    get ai_assistants_landing_path
    assert_response :success
    get developers_path
    assert_response :success
  end

  test "the old 2020 API docs redirect to the developer page" do
    %w[/api /api/docs /platform].each do |path|
      get path
      assert_redirected_to '/developers'
    end
  end
end
