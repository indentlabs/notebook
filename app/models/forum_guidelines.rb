# The forums' community guidelines, shown on the website's help page (/help/community-guidelines)
# and in the mobile app before someone's first post (GET /api/v1/forum/guidelines).
module ForumGuidelines
  VERSION = '2026-12-19'.freeze
  CONTACT_EMAIL = 'hello@notebook.ai'.freeze

  INTRO = "The Notebook.ai forums are a place for writers, worldbuilders and roleplayers to share ideas " \
          "and help each other. To keep them friendly and useful, everyone who posts agrees to these guidelines.".freeze

  RULES = [
    { title: 'Be kind',
      body: 'Critique ideas, not people. No harassment, bullying, threats or slurs, and no attacks on anyone for who they are.' },
    { title: 'Keep it suitable for everyone',
      body: 'No sexual content, and no graphic violence or gore outside a story that needs it. Mark story spoilers and mature themes with spoiler tags.' },
    { title: 'No spam or self-promotion',
      body: "Don't post ads, referral links or the same message in many places. Sharing your own work is welcome where a board invites it." },
    { title: "Respect others' work and privacy",
      body: "Only post writing and art you have the right to share, and never share someone else's personal information." },
    { title: 'Stay on topic',
      body: 'Post in the board that fits, and start a new topic for a new subject.' },
    { title: 'Report problems',
      body: 'Use Report on any post or message that breaks these guidelines, and block people you don\'t want to hear from. Moderators review every report.' }
  ].freeze

  CONSEQUENCES = 'Moderators can remove posts that break these guidelines and suspend accounts that keep doing it.'.freeze

  def self.as_json_for_api
    {
      version:      VERSION,
      intro:        INTRO,
      rules:        RULES,
      consequences: CONSEQUENCES,
      contact:      CONTACT_EMAIL,
      url:          'https://www.notebook.ai/help/community-guidelines'
    }
  end
end
