# What happens when a player gives an item to an NPC that wants it, or uses an
# item in the right location.
#
# text      what the player is told
# gives     new items the player receives
# takes     whether the item itself is gone afterwards
# once      whether every player can do this only once
# title     how the player is known from then on
# announces what everyone in the world is told, with {player} for the name
Effect = Struct.new(:text, :gives, :takes, :once, :title, :announces, keyword_init: true)
