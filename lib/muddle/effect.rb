# What happens when a player gives an item to an NPC that wants it, or uses an
# item in the right location.
#
# text      what the player is told
# gives     new items the player receives
# takes     whether the item itself is gone afterwards
# once      whether every player can do this only once
# title     how the player is known from then on
# phrases   other things players can type to do this, such as "light bonfire"
# announces what everyone in the world is told, with {player} for the name
Effect = Struct.new(:text, :gives, :takes, :once, :title, :phrases, :announces, keyword_init: true) do
  # Upper case, articles and extra spaces make no difference in phrases.
  def self.plain(phrase)
    (phrase.downcase.split - %w[the a an]).join(" ")
  end
end
