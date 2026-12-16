# Answers a Wordsmith panel lookup from the local wordsmith_entries table.
#
#   Wordsmith::Lookup.new("Running").call
#   # => { found: true, word: "run", query: "running", senses: [...], rhymes: [...], ... }
module Wordsmith
  class Lookup
    MAX_QUERY_LENGTH  = 60
    MAX_RHYMES        = 150
    MAX_NEAR_RHYMES   = 60

    # WordNet's base-form rules ("morphy"), tried in order when a word isn't
    # found as typed: "cities" -> "city", "running" -> "runn" -> "run".
    SUFFIX_RULES = [
      ['ies', 'y'], ['ses', 's'], ['xes', 'x'], ['zes', 'z'], ['ches', 'ch'], ['shes', 'sh'],
      ['men', 'man'], ['es', 'e'], ['es', ''], ['s', ''],
      ['ied', 'y'], ['ed', 'e'], ['ed', ''], ['ing', 'e'], ['ing', ''],
      ['est', 'e'], ['est', ''], ['er', 'e'], ['er', ''], ['ly', '']
    ].freeze

    IRREGULAR_FORMS = {
      'ran' => 'run', 'went' => 'go', 'gone' => 'go', 'was' => 'be', 'were' => 'be', 'been' => 'be', 'is' => 'be', 'am' => 'be', 'are' => 'be',
      'had' => 'have', 'has' => 'have', 'did' => 'do', 'done' => 'do', 'does' => 'do', 'said' => 'say', 'made' => 'make',
      'took' => 'take', 'taken' => 'take', 'came' => 'come', 'saw' => 'see', 'seen' => 'see', 'knew' => 'know', 'known' => 'know',
      'got' => 'get', 'gotten' => 'get', 'gave' => 'give', 'given' => 'give', 'found' => 'find', 'thought' => 'think',
      'told' => 'tell', 'felt' => 'feel', 'brought' => 'bring', 'began' => 'begin', 'begun' => 'begin', 'kept' => 'keep',
      'held' => 'hold', 'stood' => 'stand', 'heard' => 'hear', 'meant' => 'mean', 'met' => 'meet', 'paid' => 'pay',
      'sat' => 'sit', 'spoke' => 'speak', 'spoken' => 'speak', 'led' => 'lead', 'grew' => 'grow', 'grown' => 'grow',
      'lost' => 'lose', 'fell' => 'fall', 'fallen' => 'fall', 'sent' => 'send', 'built' => 'build', 'understood' => 'understand',
      'drew' => 'draw', 'drawn' => 'draw', 'broke' => 'break', 'broken' => 'break', 'spent' => 'spend', 'rose' => 'rise',
      'risen' => 'rise', 'drove' => 'drive', 'driven' => 'drive', 'bought' => 'buy', 'wore' => 'wear', 'worn' => 'wear',
      'chose' => 'choose', 'chosen' => 'choose', 'sought' => 'seek', 'threw' => 'throw', 'thrown' => 'throw',
      'caught' => 'catch', 'fought' => 'fight', 'taught' => 'teach', 'slept' => 'sleep', 'wrote' => 'write',
      'written' => 'write', 'ate' => 'eat', 'eaten' => 'eat', 'flew' => 'fly', 'flown' => 'fly', 'hid' => 'hide',
      'hidden' => 'hide', 'shook' => 'shake', 'shaken' => 'shake', 'swam' => 'swim', 'sang' => 'sing', 'sung' => 'sing',
      'rang' => 'ring', 'rung' => 'ring', 'struck' => 'strike', 'stole' => 'steal', 'stolen' => 'steal', 'froze' => 'freeze',
      'frozen' => 'freeze', 'forgot' => 'forget', 'forgotten' => 'forget', 'bit' => 'bite', 'bitten' => 'bite',
      'fled' => 'flee', 'slid' => 'slide', 'swore' => 'swear', 'sworn' => 'swear', 'tore' => 'tear', 'torn' => 'tear',
      'woke' => 'wake', 'woken' => 'wake', 'wept' => 'weep', 'crept' => 'creep', 'knelt' => 'kneel', 'dealt' => 'deal',
      'dreamt' => 'dream', 'leapt' => 'leap', 'clung' => 'cling', 'flung' => 'fling', 'stung' => 'sting', 'swung' => 'swing',
      'children' => 'child', 'feet' => 'foot', 'teeth' => 'tooth', 'mice' => 'mouse', 'geese' => 'goose', 'people' => 'person',
      'better' => 'good', 'best' => 'good', 'worse' => 'bad', 'worst' => 'bad',
      'rode' => 'ride', 'ridden' => 'ride', 'drank' => 'drink', 'drunk' => 'drink', 'blew' => 'blow', 'blown' => 'blow',
      'shot' => 'shoot', 'sold' => 'sell', 'won' => 'win', 'laid' => 'lay', 'shone' => 'shine', 'stuck' => 'stick',
      'sank' => 'sink', 'sunk' => 'sink', 'hung' => 'hang', 'dug' => 'dig', 'fed' => 'feed', 'bled' => 'bleed',
      'bent' => 'bend', 'lent' => 'lend', 'swept' => 'sweep', 'left' => 'leave', 'lit' => 'light', 'bound' => 'bind',
      'spun' => 'spin', 'sprang' => 'spring', 'sprung' => 'spring', 'shrank' => 'shrink', 'shrunk' => 'shrink',
      'women' => 'woman', 'knives' => 'knife', 'wives' => 'wife', 'wolves' => 'wolf'
    }.freeze

    # Forms of "be" don't follow any rule, and the rules would offer "bed" and "bing".
    FORMS_OF_BE = %w(be am is are was were been being).freeze

    ARPABET_IPA = {
      'AA' => 'ɑ', 'AE' => 'æ', 'AH' => 'ʌ', 'AO' => 'ɔ', 'AW' => 'aʊ', 'AY' => 'aɪ', 'B' => 'b', 'CH' => 'tʃ', 'D' => 'd',
      'DH' => 'ð', 'EH' => 'ɛ', 'ER' => 'ɝ', 'EY' => 'eɪ', 'F' => 'f', 'G' => 'ɡ', 'HH' => 'h', 'IH' => 'ɪ', 'IY' => 'i',
      'JH' => 'dʒ', 'K' => 'k', 'L' => 'l', 'M' => 'm', 'N' => 'n', 'NG' => 'ŋ', 'OW' => 'oʊ', 'OY' => 'ɔɪ', 'P' => 'p',
      'R' => 'ɹ', 'S' => 's', 'SH' => 'ʃ', 'T' => 't', 'TH' => 'θ', 'UH' => 'ʊ', 'UW' => 'u', 'V' => 'v', 'W' => 'w',
      'Y' => 'j', 'Z' => 'z', 'ZH' => 'ʒ'
    }.freeze
    UNSTRESSED_IPA = { 'AH' => 'ə', 'ER' => 'ɚ' }.freeze

    # Consonant clusters English allows at the start of a syllable; used to put
    # IPA stress marks before "spl" in "explain" rather than just before "l".
    ONSETS = %w(
      P_L P_R B_L B_R T_R D_R K_L K_R G_L G_R F_L F_R TH_R SH_R S_P S_T S_K S_M S_N S_L S_W T_W D_W K_W G_W TH_W
      P_Y B_Y F_Y K_Y M_Y HH_Y V_Y S_P_L S_P_R S_T_R S_K_R S_K_W S_P_Y S_K_Y
    ).map { |onset| onset.split('_') }.to_set.freeze

    def self.normalize(text)
      text.to_s
          .tr("‘’", "''")
          .gsub(/\A[^\p{L}\p{N}]+|[^\p{L}\p{N}]+\z/u, '')
          .sub(/'s\z/i, '')
          .squish
          .downcase
          .first(MAX_QUERY_LENGTH)
    end

    def self.available?
      WordsmithEntry.exists?
    end

    MAX_SOUNDS = 1500

    # How each of a list of words sounds, for the editor's Verse check:
    #
    #   Wordsmith::Lookup.sounds(%w(lantern again))
    #   # => { "lantern" => { syllables: 2, stress: "10", rhyme: "AE N T ER N", near: "..." }, ... }
    #
    # stress has a digit per syllable: 1 stressed, 2 lightly stressed, 0 unstressed.
    # Words the pronouncing dictionary doesn't know are left out.
    def self.sounds(words)
      words = words.first(MAX_SOUNDS).map { |word| normalize(word) }.reject(&:blank?).uniq

      WordsmithEntry.where(word: words).where.not(pronunciation: nil)
                    .pluck(:word, :pronunciation, :syllables, :rhyme_key, :near_rhyme_key)
                    .to_h do |word, pronunciation, syllables, rhyme_key, near_rhyme_key|
                      [word, { syllables: syllables, stress: pronunciation.scan(/\d/).join, rhyme: rhyme_key, near: near_rhyme_key }]
                    end
    end

    # names: also suggest names that sound like the word when it has meanings of its
    # own (the editor asks for this when the word is the name of one of the writer's pages).
    def initialize(text, names: false)
      @query = self.class.normalize(text)
      @names = names
    end

    def call
      return { found: false, query: @query } if @query.blank?

      surface = WordsmithEntry.find_by(word: @query)
      base    = base_form_entry
      lemma   = surface&.senses.present? ? surface : base
      sounds  = surface || WordsmithEntry.find_by(word: @query.split.last)
      return { found: false, query: @query, names: names_like(nil) }.compact unless lemma || surface

      related_entry = [surface, lemma, base].compact.find { |entry| entry.related.present? }

      {
        found:         true,
        query:         @query,
        word:          (lemma || surface).word,
        # "ran" is shown as "run"; "running" has its own entry but links to "run".
        base_form:     lemma == base ? base&.word : nil,
        see_also:      lemma == surface && base && base != surface ? base.word : nil,
        pronunciation: pronunciation_for(sounds),
        senses:        lemma&.parsed_senses || [],
        related:       related_entry&.parsed_related || [],
        related_to:    related_entry && related_entry != (lemma || surface) ? related_entry.word : nil,
        rhymes:        rhymes_for(sounds),
        near_rhymes:   near_rhymes_for(sounds),
        forms:         forms_for(lemma || surface),
        # A word with no meanings here is most likely a name
        names:         lemma.nil? || @names ? names_like(surface) : nil
      }
    end

    # The spellings a word may take in a sentence, the word itself first: "run", "ran",
    # "runs", "running". It's SUFFIX_RULES and IRREGULAR_FORMS run in reverse, so some
    # of what it returns aren't words ("bigs"); that's harmless, since nobody writes
    # them. What isn't harmless is a real but different word, which forms_for removes.
    def self.possible_forms(word, adjective: false, syllables: nil)
      return [word] if word.include?(' ') || word.length < 2 || word !~ /\A[a-z]+\z/
      return FORMS_OF_BE if word == 'be'

      irregular      = IRREGULAR_FORMS.select { |_, base| base == word }.keys
      stem_without_e = word.end_with?('e') && !word.end_with?('ee', 'ye', 'oe') ? word.chomp('e') : nil
      consonant_y    = word =~ /[^aeiou]y\z/
      doubled        = word =~ /[^aeiou][aeiou][^aeiouwxy]\z/ ? word + word[-1] : nil

      forms = [word] + irregular

      # Plurals and "she runs"
      forms << (consonant_y ? "#{word.chomp('y')}ies" : (word =~ /(s|x|z|ch|sh)\z/ ? "#{word}es" : "#{word}s"))

      # A word with irregular forms doesn't also take the regular ones ("runned", "gooder")
      endings = ['ing']
      endings << 'ed' if irregular.empty?
      endings += %w(er est) if adjective && irregular.empty?

      endings.each do |ending|
        if word.end_with?('ie') && ending == 'ing'
          forms << "#{word.chomp('ie')}ying"
        elsif consonant_y && ending != 'ing'
          forms << "#{word.chomp('y')}i#{ending}"
        elsif stem_without_e
          forms << "#{stem_without_e}#{ending}"
        else
          # "running" doubles its consonant; longer words do or don't by dialect
          # ("traveled", "travelled"), and one-syllable words always do
          forms << "#{word}#{ending}" unless doubled && syllables == 1
          forms << "#{doubled}#{ending}" if doubled
        end
      end

      forms.uniq
    end

    private

    # The forms of a word the editor should find along with it ("runs", "running" and
    # "ran" for "run"): possible_forms, less any that the dictionary knows as a
    # different word ("hoping" is not a form of "hop").
    def forms_for(entry)
      adjective = entry.parsed_senses.any? { |sense| sense['pos'].to_s.start_with?('adj') }
      candidates = self.class.possible_forms(entry.word, adjective: adjective, syllables: entry.syllables)
      return candidates if entry.word == 'be'

      words_of_their_own = WordsmithEntry.where(word: candidates).where.not(senses: nil).pluck(:word).to_set

      candidates.select do |candidate|
        candidate == entry.word ||
          !words_of_their_own.include?(candidate) ||
          IRREGULAR_FORMS[candidate] == entry.word ||
          candidate.end_with?('ying') && entry.word.end_with?('ie') ||
          candidate.start_with?(entry.word + entry.word[-1]) || # a doubled consonant can only be this word's
          base_form_entry(candidate)&.word == entry.word
      end
    end

    MAX_NAMES_ENDING   = 18
    MAX_NAMES_STARTING = 12
    NAME_LENGTHS       = (3..10).freeze

    # Names that sound like the query, for a writer who is naming someone: those that
    # end like it ("Mara": Cara, Lara, Amara) and those that start like it (Maran,
    # Marek). The query is usually a name itself, often an invented one the dictionary
    # has never heard of, so this goes by spelling as well as by rhyme. Names come
    # from the pronouncing dictionary, which is mostly names: its words that have no
    # meaning in WordNet and aren't everyday words.
    #
    #   => { ends: ["Cara", "Lara", ...], starts: ["Maran", ...] }, or nil if there are none
    def names_like(entry)
      return nil unless @query.match?(/\A[a-z]{3,}\z/)

      ending   = @query.length <= 5 ? @query.last(3) : @query.last(4)
      beginning = @query.first(3)

      ends = []
      ends += name_candidates(WordsmithEntry.where(rhyme_key: entry.rhyme_key), entry) if entry&.rhyme_key
      ends += name_candidates(WordsmithEntry.where('word LIKE ?', "%#{ending}"), entry)
      ends = closest_names(ends)

      starts = closest_names(name_candidates(WordsmithEntry.where('word LIKE ?', "#{beginning}%"), entry) - ends)

      ends   = ends.first(MAX_NAMES_ENDING)
      starts = starts.first(MAX_NAMES_STARTING)
      return nil if ends.empty? && starts.empty?

      { ends: ends.map(&:capitalize), starts: starts.map(&:capitalize) }
    end

    def name_candidates(scope, entry)
      rows = scope.where(common: false, senses: nil)
                  .where.not(pronunciation: nil)
                  .where.not(word: @query)
                  .where('length(word) BETWEEN ? AND ?', NAME_LENGTHS.min, NAME_LENGTHS.max)
                  .order(:word).limit(400)
                  .pluck(:word, :pronunciation, :syllables)

      names = rows.select do |word, pronunciation, syllables|
        word.match?(/\A[a-z]+\z/) &&
          pronunciation.count('1') == 1 && # acronyms are read letter by letter, with several stresses
          (entry.nil? || entry.syllables.nil? || (syllables - entry.syllables).abs <= 1)
      end.map(&:first)

      names - inflected_words(names)
    end

    # The pronouncing dictionary also holds "talked" and "walks", which have no entry
    # of their own in WordNet but aren't names: their base form is a word.
    def inflected_words(words)
      stems = {}
      words.each do |word|
        [['ing', ''], ['ing', 'e'], ['ed', ''], ['ed', 'e'], ['es', ''], ['s', '']].each do |suffix, replacement|
          next unless word.end_with?(suffix) && word.length - suffix.length >= 3

          (stems[word.delete_suffix(suffix) + replacement] ||= []) << word
        end
      end
      return [] if stems.empty?

      WordsmithEntry.where(word: stems.keys).where.not(senses: nil).pluck(:word).flat_map { |stem| stems[stem] }.uniq
    end

    # Nearest in length to the query first, then alphabetical.
    def closest_names(names)
      names.uniq.sort_by { |name| [(name.length - @query.length).abs, name] }
    end

    def base_form_entry(word = @query)
      candidates = [IRREGULAR_FORMS[word]].compact
      SUFFIX_RULES.each do |suffix, replacement|
        next unless word.end_with?(suffix)

        stem = word.delete_suffix(suffix) + replacement
        next if stem.length < 3

        candidates << stem
        candidates << stem[0..-2] if replacement.empty? && stem =~ /([b-df-hj-np-tv-z])\1\z/ # "running" -> "runn" -> "run"
      end

      candidates.uniq.each do |candidate|
        entry = WordsmithEntry.find_by(word: candidate)
        return entry if entry&.senses.present?
      end

      nil
    end

    def pronunciation_for(entry)
      return nil unless entry&.pronunciation

      { ipa: self.class.ipa(entry.pronunciation), syllables: entry.syllables }
    end

    # Most common first within each syllable count, so "the" leads with "a"
    # rather than "ca".
    def rhymes_for(entry)
      return [] unless entry&.rhyme_key

      WordsmithEntry.where(rhyme_key: entry.rhyme_key, common: true)
                    .where.not(word: entry.word)
                    .order(:syllables, frequency: :desc, word: :asc)
                    .limit(MAX_RHYMES)
                    .pluck(:word, :syllables)
                    .group_by(&:last)
                    .map { |syllables, words| { syllables: syllables, words: words.map(&:first) } }
    end

    # Near (slant) rhymes have the same vowels and the same kinds of consonants
    # but aren't perfect rhymes: "grief" -> "sleeve", "peace" (see
    # Wordsmith::Importer::CONSONANT_CLASSES).
    def near_rhymes_for(entry)
      return [] unless entry&.near_rhyme_key

      WordsmithEntry.where(near_rhyme_key: entry.near_rhyme_key, common: true)
                    .where.not(rhyme_key: entry.rhyme_key)
                    .order(frequency: :desc, word: :asc)
                    .limit(MAX_NEAR_RHYMES)
                    .pluck(:word)
    end

    # "K AA1 N S T AH0 N T L IY0" -> "ˈkɑnstəntli"
    def self.ipa(arpabet)
      phones = arpabet.split
      vowel  = ->(phone) { phone =~ /\d/ }
      marks  = {}

      if phones.count(&vowel) > 1
        phones.each_with_index do |phone, index|
          stress = phone[/[12]\z/] or next

          # The stress mark goes before the syllable, so pull in the consonants
          # in front of the vowel for as long as they form a legal onset.
          start = index
          start -= 1 if start.positive? && !vowel.(phones[start - 1])
          start -= 1 while start.positive? && !vowel.(phones[start - 1]) && ONSETS.include?(phones[(start - 1)...index])
          marks[start] = stress == '1' ? 'ˈ' : 'ˌ'
        end
      end

      phones.each_with_index.map do |phone, index|
        base = phone.delete('0-9')
        "#{marks[index]}#{(phone.end_with?('0') && UNSTRESSED_IPA[base]) || ARPABET_IPA[base] || base.downcase}"
      end.join
    end
  end
end
