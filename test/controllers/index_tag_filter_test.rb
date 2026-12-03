require 'test_helper'

# Tag filtering on the other index pages that share FiltersByPageTags:
# content pages (characters here), documents, and document folders.
class IndexTagFilterTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = users(:one)
    UserContentTypeActivator.find_or_create_by!(user: @user, content_type: 'Character')
    sign_in @user
  end

  # Titles in the main document list, leaving out the unfiltered "recent" panels
  def listed_document_titles
    css_select('ul li h3').map { |heading| heading.text.strip }
  end

  test "characters: filtering by a tag shared by several pages shows all of them" do
    hero     = Character.create!(user: @user, name: "Hero Person")
    sidekick = Character.create!(user: @user, name: "Sidekick Person")
    villain  = Character.create!(user: @user, name: "Villain Person")
    [hero, sidekick].each { |character| character.update_tags(["Protagonist"]) }
    villain.update_tags(["Antagonist"])

    get characters_path(tag: ["protagonist"])

    assert_response :success
    assert_select 'input[name="tag[]"][value="protagonist"]', count: 1
    assert_includes response.body, "Hero Person"
    assert_includes response.body, "Sidekick Person"
    assert_not_includes response.body, "Villain Person"
  end

  test "characters: pagination links keep the tag filter" do
    51.times { |i| Character.create!(user: @user, name: "Extra #{i}").update_tags(["Crowd"]) }

    get characters_path(tag: ["crowd"])

    assert_select "a[href=?]", characters_path(tag: ["crowd"], page: 2)
  end

  test "documents: filtering by tag and status together" do
    draft_one = Document.create!(user: @user, title: "Draft One",  status: 'draft')
    draft_two = Document.create!(user: @user, title: "Draft Two",  status: 'draft')
    idea      = Document.create!(user: @user, title: "Idea Notes", status: 'idea')
    Document.create!(user: @user, title: "Loose Draft", status: 'draft')
    [draft_one, draft_two, idea].each { |document| document.update_tags(["Book One"]) }

    get documents_path(tag: ["book-one"], statuses: ['draft'])

    assert_response :success
    assert_equal ["Draft One", "Draft Two"], listed_document_titles.sort
  end

  test "documents: the tag menu lists a shared tag once and marks the chosen one" do
    2.times { |i| Document.create!(user: @user, title: "Chapter #{i}").update_tags(["Chapter"]) }

    get documents_path(tag: "chapter")

    assert_response :success
    assert_select "select option[value=?][selected]", documents_path(tag: ["chapter"]), count: 1
  end

  test "folders: filtering documents by tag inside a folder" do
    folder = Folder.create!(title: "Manuscript", context: 'Document', user: @user)
    tagged = Document.create!(user: @user, title: "Tagged Chapter",   folder: folder)
    Document.create!(user: @user, title: "Untagged Chapter", folder: folder)
    tagged.update_tags(["Revise"])

    get folder_path(folder, tag: ["revise"])

    assert_response :success
    assert_equal ["Tagged Chapter"], listed_document_titles
  end

  test "creating a page without a tag field works" do
    post characters_path, params: { character: { name: "No Tags Here" } }

    assert_response :redirect
    assert Character.exists?(name: "No Tags Here", user: @user)
  end
end
