require 'test_helper'

# Serialized columns read stored values the way Rails 7.0 did, so rows saved
# in older formats keep loading after the upgrade.
class LegacyYamlColumnTest < ActiveSupport::TestCase
  setup do
    @array = LegacyYamlColumn.new(Array)
    @hash  = LegacyYamlColumn.new(Hash)
  end

  test "YAML written by earlier versions loads" do
    assert_equal ['Character', 'Location'], @array.load("---\n- Character\n- Location\n")
    assert_equal({ 'name' => ['a', 'b'] }, @hash.load("---\nname:\n- a\n- b\n"))
  end

  test "values a json column already decoded come back as they are" do
    assert_equal [20, 25, 20], @array.load([20, 25, 20])
    assert_equal({ '1' => 40 }, @hash.load({ '1' => 40 }))
  end

  test "plain text from before a column was serialized comes back as it is" do
    assert_equal 'Character', @array.load('Character')
  end

  test "empty columns load as an empty array or hash" do
    assert_equal [], @array.load(nil)
    assert_equal({}, @hash.load(nil))
    assert_equal [], @array.load("--- \n...\n")
  end

  test "dumps YAML and refuses the wrong type, like before" do
    assert_equal "---\n- Character\n", @array.dump(['Character'])
    assert_nil @array.dump(nil)
    assert_raises(ActiveRecord::SerializationTypeMismatch) { @array.dump('Character') }
    assert_raises(ActiveRecord::SerializationTypeMismatch) { @array.load("--- Character\n") }
  end

  test "a document analysis with arrays stored straight in its json columns loads" do
    analysis = DocumentAnalysis.create!(document: documents(:one))
    # Raw SQL, so the values land as JSON without going through the coder
    DocumentAnalysis.where(id: analysis.id).update_all(%q(words_per_sentence = '[9, 12]', n_syllable_words = '{"1": 7}'))

    analysis.reload

    assert_equal [9, 12], analysis.words_per_sentence
    assert_equal({ '1' => 7 }, analysis.n_syllable_words)
  end

  test "values saved through the model round-trip" do
    analysis = DocumentAnalysis.create!(document: documents(:one), words_per_sentence: [3, 4], hate_trigger_words: ['x'])

    analysis.reload

    assert_equal [3, 4], analysis.words_per_sentence
    assert_equal ['x'], analysis.hate_trigger_words
  end
end
