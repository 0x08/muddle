# The part of the engine that deals with things to discover: darkness, locked
# exits, and items that do something.
module Adventure
  private

  # Darkness

  def lit?(location)
    !location.dark? || location.items.any?(Light) ||
      @players.each_value.any? { |p| p.location.equal?(location) && p.inventory.any?(Light) }
  end

  def too_dark?(player)
    return false if lit?(player.location)
    tell("It's too dark to see anything here.", player)
    true
  end

  # All that people without a light can make out is where they came from.
  def describe_darkness(player)
    back = player.location.exits_for(player).select { |way| way.destination == player.came_from }
    player.deliver(
      type: "room", name: "Darkness", dark: true, safe: player.location.safe?, items: [], characters: [],
      description: "It's pitch dark. You can't see your hand in front of your eyes, let alone what else is here.",
      exits: describe_exits(player, back),
    )
  end

  # Exits

  def describe_exits(player, exits)
    exits.map do |way|
      { id: way.destination, name: find_location(way.destination).name, direction: way.direction, closed: !can_open?(player, way) }
    end
  end

  def can_open?(player, way)
    way.keys.nil? || !key_for(player, way).nil?
  end

  def key_for(player, way)
    player.inventory.find { |item| way.keys.include?(item.id) }
  end

  # When a player has just come to a new location. Those who don't stay there
  # don't get to see it either.
  def arrive(player)
    location = player.location
    effects = location.enter.select do |name, effect|
      (effect.from.nil? || effect.from.include?(player.came_from)) && applies?(effect, "location/#{location.id}/#{name}", player)
    end
    describe_location(player) if effects.each_value.none?(&:to)
    effects.each do |name, effect|
      perform(effect, "location/#{location.id}/#{name}", player, nil)
      break unless player.location.equal?(location)
    end
  end

  # Things to do with items

  def give(player, argument)
    what, who = argument.split(/\s+to\s+/i, 2)
    return tell("Give what to who?", player) if who.nil?
    item = find(player.inventory, what)
    return tell("You aren't carrying that.", player) if item.nil?
    return if too_dark?(player)
    receiver = find(characters_in(player.location) - [player], who)
    if receiver.nil?
      tell("You don't see them here.", player)
    elsif receiver.is_a?(Player)
      give_to_player(player, receiver, item)
    elsif fighting?(receiver)
      tell("#{receiver} has other things to worry about right now.", player)
    elsif (effect = receiver.wants[item.id])
      announce("#{player} gives something to #{receiver}.", player.location, except: player)
      perform(effect, "npc/#{receiver.id}/#{item.id}", player, item, speaker: receiver)
    else
      tell("#{receiver} doesn't want that.", player)
    end
  end

  def give_to_player(player, receiver, item)
    if receiver.inventory.size >= self.class::MAX_CARRIED
      return tell("#{receiver} can't carry any more.", player)
    end
    return tell("#{receiver} has enough of those: #{item}.", player) if enough?(receiver, item)
    transfer(item, player.inventory, receiver.inventory)
    tell("You give #{receiver}: #{item}.", player)
    tell("#{player} gives you: #{item}.", receiver)
    add_note(receiver, "item/#{item.id}")
  end

  def use(player, argument)
    return tell("Use what?", player) if argument.empty?
    item = find(player.inventory, argument)
    return tell("You aren't carrying that.", player) if item.nil?
    if (effect = player.location.uses[item.id])
      return if too_dark?(player)
      perform(effect, "location/#{player.location.id}/#{item.id}", player, item)
    elsif item.is_a?(Food)
      eat(player, argument)
    elsif [Weapon, Armor, Light].include?(item.class) || opens_something?(player, item)
      tell("No need, carrying it is enough.", player)
    else
      tell("Nothing happens.", player)
    end
  end

  # Whether the text is a phrase for something that can be done here.
  def use_phrase(player, text)
    phrase = Effect.plain(text)
    location = player.location
    found = location.uses.merge(location.actions).select { |_, e| e.phrases.include?(phrase) }
    return false if found.empty?
    return true if too_dark?(player)
    # The same words can do different things, depending on the player.
    id, effect = found.find { |name, e| applies?(e, "location/#{location.id}/#{name}", player) } || found.first
    key = "location/#{location.id}/#{id}"
    item = player.inventory.find { |i| i.id == id }
    if item || location.actions.key?(id) || (effect.once && player.done.include?(key))
      perform(effect, key, player, item)
    else
      tell("You don't have what you need for that.", player)
    end
    true
  end

  def opens_something?(player, item)
    player.location.exits_for(player).any? { |way| way.keys&.include?(item.id) }
  end

  def eat(player, argument)
    return tell("Eat or drink what?", player) if argument.empty?
    item = find(player.inventory.grep(Food), argument)
    return tell("You don't have anything like that to eat or drink.", player) if item.nil?
    return tell("You are in perfect health. Better save it for later.", player) if player.hitpoints >= player.max_hitpoints
    player.hitpoints = [player.hitpoints + item.heals, player.max_hitpoints].min
    consume(item, player)
    tell("You finish: #{item}. Your health is #{player.hitpoints} of #{player.max_hitpoints}.", player)
    announce("#{player} finishes: #{item}.", player.location, except: player)
  end

  def perform(effect, key, player, item, speaker: nil)
    return tell("You have already done that.", player) if effect.once && player.done.include?(key)
    unless applies?(effect, key, player)
      return tell(effect.otherwise || "Nothing happens.", player) if speaker.nil?
      return tell(effect.otherwise ? "#{speaker} says: #{effect.otherwise}" : "#{speaker} doesn't want that now.", player, style: effect.otherwise ? "speech" : "normal")
    end
    player.done << key unless player.done.include?(key)
    consume(item, player) if effect.takes
    text = speaker ? "#{speaker} says: #{effect.text}" : effect.text
    tell(text, player, style: speaker ? "speech" : "normal") if effect.text
    effect.gives.each do |gift|
      player.inventory << make_copy(gift.clone, "given/#{gift.id}")
      tell("You receive: #{gift}.", player)
      add_note(player, "item/#{gift.id}")
    end
    if effect.title
      player.title = effect.title
      tell("From now on you are known as #{player.name}, #{effect.title}.", player, style: "event")
    end
    if effect.announces
      text = effect.announces.gsub("{player}", player.name)
      @players.each_value { |p| tell(text, p, style: "event") unless p.equal?(player) }
    end
    add_note(player, key)
    player.hitpoints = [player.hitpoints + effect.heals, player.max_hitpoints].min if effect.heals
    if effect.to
      player.came_from = player.location.id
      move(player, find_location(effect.to))
    end
    return if effect.damage && !survives?(player, effect.damage)
    arrive(player) if effect.to
  end

  # Whether a player meets all conditions of an effect, see Effect.
  def applies?(effect, key, player)
    !(effect.once && player.done.include?(key)) && effect.needs.all? { |k| player.meets?(k) } &&
      effect.unless.none? { |k| player.meets?(k) } && (effect.score.nil? || score_of(player) >= effect.score)
  end

  def survives?(player, damage)
    player.hitpoints = [player.hitpoints - damage, 0].max
    tell("That costs you #{damage} health. Your health is #{player.hitpoints} of #{player.max_hitpoints}.", player, style: "hurt")
    return true if player.hitpoints.positive?
    announce("#{player} collapses.", player.location, except: player)
    everyone.each { |c| c.target = nil if c.target.equal?(player) }
    player.target = nil
    wake_up(player)
    false
  end

  # Treasure

  def treasures
    @configuration.items.each_value.select { |item| item.value.positive? }
  end

  # Every treasure counts once: while it's carried, or after it was left in a
  # treasury.
  def score_of(player)
    treasures.select { |item| player.done.include?("treasure/#{item.id}") || player.meets?("item/#{item.id}") }.sum(&:value)
  end

  def score(player, _argument = "")
    return tell("There are no treasures to collect in this world.", player) if treasures.empty?
    tell("Your treasures are worth #{score_of(player)} of #{treasures.sum(&:value)}.", player)
  end

  # Whether an item is a treasure that this player still had to bring here.
  def store_treasure(player, item)
    key = "treasure/#{item.id}"
    return false unless player.location.treasury? && item.value.positive? && !player.done.include?(key)
    player.done << key
    consume(item, player)
    tell("You put it with your treasures: #{item}.", player)
    announce("#{player} puts away: #{item}.", player.location, except: player)
    score(player)
    true
  end

  def consume(item, player)
    player.inventory.delete_if { |i| i.equal?(item) }
    return_home(item)
  end

  # Unique items go back to where they were found, or they'd be gone forever.
  def return_home(item)
    find_location(item.home)&.items&.push(item) unless item.copy || item.respawn
  end

  # The journal

  def add_note(player, key)
    return if player.notes.include?(key) || !@configuration.notes.key?(key)
    player.notes << key
    how = " Type journal to read it." if player.notes.size == 1
    tell("(You add something to your journal.#{how})", player, style: "event")
  end

  def journal(player, _argument)
    notes = player.notes.filter_map { |key| @configuration.notes[key] }
    return tell("Your journal is empty.", player) if notes.empty?
    tell(["In your journal:", *notes].join("\n• "), player)
  end
end
