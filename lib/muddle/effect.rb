# What happens when a player gives an item to an NPC that wants it, uses an item
# or does something else in the right location, or just goes there.
#
# text      what the player is told; can be nil for those who just go somewhere
# gives     new items the player receives
# takes     whether the item itself is gone afterwards
# once      whether every player can do this only once
# title     how the player is known from then on
# phrases   other things players can type to do this, such as "light bonfire"
# announces what everyone in the world is told, with {player} for the name
# heals     how much health the player regains
# damage    how much health it costs
# to        the id of the location where the player ends up
#
# It only happens to players who meet these conditions:
#
# needs     keys of what they must have done or carry, see Player#meets?
# unless    keys of which none may apply
# score     what their treasures must be worth
# from      ids of the locations they must come from, when they go somewhere
# otherwise what the others are told
Effect = Struct.new(:text, :gives, :takes, :once, :title, :phrases, :announces, :heals, :damage, :to,
                    :needs, :unless, :score, :from, :otherwise, keyword_init: true) do
  # Upper case, articles and extra spaces make no difference in phrases.
  def self.plain(phrase)
    (phrase.downcase.split - %w[the a an]).join(" ")
  end
end
