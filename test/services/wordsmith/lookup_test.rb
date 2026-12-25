require 'test_helper'

class Wordsmith::LookupTest < ActiveSupport::TestCase
  FIXTURES = Rails.root.join('test', 'fixtures', 'files', 'wordsmith')

  setup do
    Wordsmith::Importer.new(
      wordnet_dir: FIXTURES.join('dict').to_s,
      cmu_file:    FIXTURES.join('cmu.js').to_s,
      moby_file:   FIXTURES.join('moby.txt').to_s,
      logger:      Logger.new(nil)
    ).import!
  end

  def lookup(text)
    Wordsmith::Lookup.new(text).call
  end

  test "imports every word from all three sources" do
    assert WordsmithEntry.exists?(word: 'grief')    # WordNet + CMU + Moby
    assert WordsmithEntry.exists?(word: 'explain')  # CMU only
    assert WordsmithEntry.exists?(word: 'cunning')  # CMU + Moby
    assert_nil WordsmithEntry.find_by(word: 'grief(2)')
  end

  test "only ordinary words are offered as rhymes" do
    assert WordsmithEntry.find_by(word: 'beef').common
    refute WordsmithEntry.find_by(word: 'japan').common, 'proper nouns are not common'
    refute WordsmithEntry.find_by(word: 'amd').common, 'acronyms read letter by letter are not common'
    refute WordsmithEntry.find_by(word: 'fief').common, 'words neither source shows being used are not common'
  end

  test "looks up definitions, synonyms and pronunciation" do
    result = lookup('grief')

    assert result[:found]
    assert_equal 'grief', result[:word]
    assert_equal 'intense sorrow caused by loss of a loved one (especially by death)', result[:senses].first['definition']
    assert_equal %w(heartache heartbreak), result[:senses].first['synonyms']
    assert_equal({ ipa: 'ɡɹif', syllables: 1 }, result[:pronunciation])
  end

  test "parses examples and verb frames" do
    sense = lookup('run')[:senses].first

    assert_equal 'verb', sense['pos']
    assert_equal "move fast by using one's feet", sense['definition']
    assert_equal ["Don't run--you'll be out of breath"], sense['examples']
    assert_equal ['scarper'], sense['synonyms']
  end

  test "satellite adjectives borrow antonyms from their head" do
    sense = lookup('vehement')[:senses].first

    assert_equal ['intense'], sense['similar']
    assert_equal ['mild'], sense['antonyms']
  end

  test "related words put common words first and proper nouns last" do
    related = lookup('grief')[:related]

    assert_equal 'anguish', related.first
    assert_equal 'Sorrow Street', related.last
  end

  test "groups perfect rhymes by syllable count, most common first" do
    assert_equal [{ syllables: 1, words: %w(brief beef) }, { syllables: 2, words: %w(belief) }], lookup('grief')[:rhymes]
  end

  test "near rhymes need similar-sounding consonants" do
    assert_equal %w(sleeve), lookup('grief')[:near_rhymes]
  end

  test "frequency combines corpus usage and thesaurus appearances" do
    assert_equal 3 + 1, WordsmithEntry.find_by(word: 'grief').frequency
    assert_equal 0, WordsmithEntry.find_by(word: 'fief').frequency
  end

  test "irregular and inflected forms show their base form" do
    ran = lookup('ran')
    assert_equal 'run', ran[:word]
    assert_equal 'run', ran[:base_form]
    assert_equal 'ɹæn', ran[:pronunciation][:ipa], 'pronunciation is for the word as written'

    running = lookup('Running,')
    assert_equal 'run', running[:word]
    assert_equal ['cunning'], running[:rhymes].flat_map { |group| group[:words] }
  end

  test "lists the other forms of a word, so the editor can find them all" do
    assert_equal %w(run ran runs running), lookup('run')[:forms]
    assert_equal %w(run ran runs running), lookup('ran')[:forms], 'forms are those of the base form'
    assert_equal %w(grief griefs griefing griefed), lookup('grief')[:forms]
  end

  test "works out the forms a word might take" do
    forms = ->(word, **options) { Wordsmith::Lookup.possible_forms(word, **options) }

    assert_equal %w(glance glances glancing glanced), forms.('glance')
    assert_equal %w(carry carries carrying carried), forms.('carry')
    assert_equal %w(die dies dying died), forms.('die')
    assert_equal %w(watch watches watching watched), forms.('watch')
    assert_equal %w(hop hops hopping hopped), forms.('hop', syllables: 1)
    assert_equal %w(travel travels traveling travelling traveled travelled), forms.('travel', syllables: 2)
    assert_equal %w(big bigs bigging bigged bigger biggest), forms.('big', adjective: true, syllables: 1)
    assert_equal %w(see saw seen sees seeing), forms.('see'), 'irregular words skip the regular past tense'
    assert_equal %w(good better best goods gooding), forms.('good', adjective: true)
    assert_equal %w(be am is are was were been being), forms.('be')
    assert_equal ['ice cream'], forms.('ice cream')
  end

  test "suggests names that sound like a word with no meaning of its own" do
    name = ->(word, pronunciation, syllables, rhyme) do
      WordsmithEntry.create!(word: word, pronunciation: pronunciation, syllables: syllables, rhyme_key: rhyme, near_rhyme_key: rhyme)
    end
    name.('mara', 'M AA1 R AH0', 2, 'AA R AH')
    name.('lara', 'L AA1 R AH0', 2, 'AA R AH')
    name.('tamara', 'T AH0 M AA1 R AH0', 3, 'AA R AH')
    name.('maran', 'M AA1 R AH0 N', 2, 'AA R AH N')
    name.('nara', 'EH1 N EY1 AA1 R EY1', 4, 'EY')      # an acronym: several stresses
    name.('griefs', 'G R IY1 F S', 1, 'IY F S')          # a form of a word, not a name
    name.('grieg', 'G R IY1 G', 1, 'IY G')

    names = lookup('Mara')[:names]
    assert_equal %w(Lara Tamara), names[:ends]
    assert_equal %w(Maran), names[:starts]

    # A name the dictionary has never heard of goes by its spelling
    assert_equal({ ends: %w(Lara Mara Tamara), starts: [] }, lookup('Zara')[:names])
    assert_nil lookup('Zzyzx')[:names]

    # Ordinary words don't get names, unless asked for (the writer has a page called that)
    assert_nil lookup('grief')[:names]
    name.('leif', 'L IY1 F', 1, 'IY F')
    assert_equal({ ends: %w(Fief Leif), starts: %w(Grieg) }, Wordsmith::Lookup.new('grief', names: true).call[:names])
  end

  test "words without thesaurus entries use their base form's related words" do
    result = lookup('vehemently')

    assert_equal 'vehemently', result[:word]
    assert_equal 'vehement', result[:see_also]
    assert_equal 'vehement', result[:related_to]
    assert_includes result[:related], 'fervent'
  end

  test "normalizes selections" do
    assert_equal 'grief', Wordsmith::Lookup.normalize("  “Grief’s”  ")
    assert_equal 'well as', Wordsmith::Lookup.normalize("well   as,")
  end

  test "reports unknown words" do
    assert_equal({ found: false, query: 'xyzzy' }, lookup('xyzzy'))
    assert_equal({ found: false, query: '' }, lookup('  ...  '))
  end

  test "converts pronunciations to IPA with stress marks" do
    assert_equal 'ɪkˈspleɪn', Wordsmith::Lookup.ipa('IH0 K S P L EY1 N')
    assert_equal 'ˈviəməntli', Wordsmith::Lookup.ipa('V IY1 AH0 M AH0 N T L IY0')
    assert_equal 'ɡɹif', Wordsmith::Lookup.ipa('G R IY1 F')
  end
end
