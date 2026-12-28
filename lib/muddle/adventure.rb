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
    back = player.location.exits.select { |way| way.destination == player.came_from }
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
    way.key.nil? || player.inventory.any? { |item| item.id == way.key }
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
    id, effect = player.location.uses.find { |_, e| e.phrases.include?(phrase) }
    return false if effect.nil?
    return true if too_dark?(player)
    key = "location/#{player.location.id}/#{id}"
    item = player.inventory.find { |i| i.id == id }
    if item || (effect.once && player.done.include?(key))
      perform(effect, key, player, item)
    else
      tell("You don't have what you need for that.", player)
    end
    true
  end

  def opens_something?(player, item)
    player.location.exits.any? { |way| way.key == item.id }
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
    player.done << key unless player.done.include?(key)
    consume(item, player) if effect.takes
    text = speaker ? "#{speaker} says: #{effect.text}" : effect.text
    tell(text, player, style: speaker ? "speech" : "normal")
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
