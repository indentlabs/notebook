require 'test_helper'

# Pins the zip layout in docs/notebook_export_format.md. Importers (Notebook 2)
# rely on these keys; change both together and bump VERSION when a key's
# meaning changes.
class NotebookExportServiceTest < ActiveSupport::TestCase
  include ActionDispatch::TestProcess::FixtureFile

  setup do
    @user = users(:one)
    @universe  = Universe.create!(name: 'Eldoria', user: @user)
    @character = characters(:one)
    @character.update!(user: @user, universe: @universe)
    @location  = Location.create!(name: 'Harbor', user: @user, universe: @universe)
    @stranger  = characters(:two) # belongs to user two

    @category = AttributeCategory.create!(user: @user, name: 'overview', label: 'Overview', entity_type: 'character', position: 1)
    @role     = AttributeField.create!(user: @user, attribute_category: @category, label: 'Role', name: 'role',
                                       old_column_source: 'role', field_type: 'text_area', position: 1)
    @places   = AttributeField.create!(user: @user, attribute_category: @category, label: 'Places', name: 'places_1',
                                       field_type: 'link', position: 2, hidden: true,
                                       field_options: { 'linkable_types' => ['Location'] })
    Attribute.create!(user: @user, attribute_field: @role,   entity: @character, value: 'Captain of [[Location-' + @location.id.to_s + ']]')
    Attribute.create!(user: @user, attribute_field: @places, entity: @character, value: ["Location-#{@location.id}"].to_json)
    PageTag.create!(user: @user, page: @character, tag: 'main cast', slug: 'main-cast', color: 'blue')

    @folder   = Folder.create!(user: @user, title: 'Drafts', context: 'Document')
    @document = Document.create!(user: @user, title: 'Chapter 1', body: '<p>Hello <b>world</b></p>', universe: @universe, folder: @folder)
    @book     = Book.create!(user: @user, name: 'Book One', universe: @universe)
    BookDocument.create!(book: @book, document: @document, position: 1)
    @timeline = Timeline.create!(user: @user, name: 'History', universe: @universe)
    event = TimelineEvent.create!(timeline: @timeline, title: 'The storm', position: 1)
    TimelineEventEntity.create!(timeline_event: event, entity_type: 'Character', entity_id: @character.id)

    @image = ImageUpload.create!(user: @user, content: @character, privacy: 'public', pinned: true, position: 1,
                                 src: fixture_file_upload('gallery_test.png', 'image/png'))
  end

  def export(**options)
    file = Tempfile.new(['export', '.zip'])
    file.close
    NotebookExportService.new(@user, **options).write_to(file.path)
    entries = {}
    Zip::File.open(file.path) { |zip| zip.each { |entry| entries[entry.name] = entry.get_input_stream.read } }
    entries
  ensure
    file&.unlink
  end

  def lines(text)
    text.to_s.lines.map { |line| JSON.parse(line) }
  end

  test "writes a versioned manifest with counts" do
    manifest = JSON.parse(export['manifest.json'])

    assert_equal 'notebook.ai-export', manifest['format']
    assert_equal 1, manifest['version']
    assert_equal @user.id, manifest['user']['id']
    assert_includes manifest['page_types'], 'Character'
    assert_equal 1, manifest['counts']['Character']
    assert_equal Document.where(user: @user).count, manifest['counts']['documents']
    assert_equal 1, manifest['counts']['images']
    assert_equal [], manifest['skipped']
  end

  test "exports templates with ids, stock keys and hidden fields" do
    category = JSON.parse(export['templates.json'])['Character']['categories'].first

    assert_equal @category.id, category['id']
    role, places = category['fields']
    assert_equal [@role.id, 'role', 'text_area'], role.values_at('id', 'old_column_source', 'field_type')
    assert_equal true, places['hidden']
    assert_equal ['Location'], places['field_options']['linkable_types']
  end

  test "exports every page with raw values keyed by field id, legacy columns and tags" do
    entries = export
    characters = lines(entries['pages/Character.jsonl'])

    assert_equal [@character.id], characters.map { |page| page['id'] }, "other users' pages stay out"
    page = characters.first
    assert_equal @universe.id, page['universe_id']
    assert_equal "Captain of [[Location-#{@location.id}]]", page['values'][@role.id.to_s]
    assert_equal ["Location-#{@location.id}"], JSON.parse(page['values'][@places.id.to_s])
    assert_equal 'A test character for gallery testing', page['columns']['background']
    assert_equal [{ 'tag' => 'main cast', 'color' => 'blue' }], page['tags']

    universes = lines(entries['pages/Universe.jsonl'])
    assert_equal ['Eldoria'], universes.map { |u| u['name'] }
    assert_equal [@location.id], lines(entries['pages/Location.jsonl']).map { |l| l['id'] }
  end

  test "a stock link field with no saved value falls back to its original relation" do
    town  = Town.create!(name: 'Saltmere', user: @user, universe: @universe)
    field = AttributeField.create!(user: @user, attribute_category: @category, label: 'Birthplace', name: 'birthtowns',
                                   old_column_source: 'birthtowns', field_type: 'link', position: 3)
    CharacterBirthtown.create!(user: @user, character: @character, birthtown: town)

    page = lines(export['pages/Character.jsonl']).first

    assert_equal ["Town-#{town.id}"], JSON.parse(page['values'][field.id.to_s])
  end

  test "pages without a universe are still exported" do
    @character.update!(universe: nil)

    assert_equal [nil], lines(export['pages/Character.jsonl']).map { |page| page['universe_id'] }
  end

  test "exports documents, folders, books and timelines" do
    entries = export

    document = lines(entries['documents.jsonl']).detect { |line| line['id'] == @document.id }
    assert_equal ['Chapter 1', @folder.id, "documents/#{@document.id}.html"], document.values_at('title', 'folder_id', 'body')
    assert_equal '<p>Hello <b>world</b></p>', entries[document['body']]
    assert_equal [{ 'id' => @folder.id, 'title' => 'Drafts', 'context' => 'Document', 'parent_folder_id' => nil }],
                 JSON.parse(entries['folders.json'])
    assert_equal [@document.id], lines(entries['books.jsonl']).first['document_ids']
    event = lines(entries['timelines.jsonl']).first['events'].first
    assert_equal ['The storm', ["Character-#{@character.id}"]], event.values_at('title', 'entities')
  end

  test "exports image originals with their page and framing" do
    entries = export
    image = lines(entries['images.jsonl']).first

    assert_equal "upload-#{@image.id}", image['key']
    assert_equal "Character-#{@character.id}", image['page']
    assert_equal true, image['pinned']
    assert_equal "images/upload-#{@image.id}.png", image['file']
    assert_equal File.binread(file_fixture('gallery_test.png')), entries[image['file']].b
  end

  test "can leave image files out but keep their metadata" do
    entries = export(include_images: false)

    assert_nil lines(entries['images.jsonl']).first['file']
    assert entries.keys.none? { |name| name.start_with?('images/') }
  end

  test "an unreadable image is skipped and listed, not fatal" do
    @image.update_columns(src_file_name: 'gone.png')
    FileUtils.rm_f(@image.src.path(:original))

    entries  = export
    manifest = JSON.parse(entries['manifest.json'])

    assert_equal [], lines(entries['images.jsonl'])
    assert_equal "upload-#{@image.id}", manifest['skipped'].first['key']
  end
end
