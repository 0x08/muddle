# The part of the engine that deals with fights.
#
# A fight goes on by itself, a blow at a time, until somebody is defeated or
# one of the two is no longer there.
module Combat
  BLOW_SECONDS = 2
  HIT_CHANCE = 0.75
  # What bare hands do; weapons add their damage to this.
  BLOW_DAMAGE = 1..2
  # How long aggressive characters look at somebody before they attack, and
  # how much of a head start people get when they run.
  NOTICE_SECONDS = 3
  CHASE_SECONDS = 2
  # Below this part of their health, players are reminded of their food.
  HURT = 0.5

  private

  def attack(player, argument)
    return tell("Attack who?", player) if argument.empty?
    return tell("This is a safe place. Nobody can fight here.", player) if player.location.safe?
    return if too_dark?(player)
    opponent = find(characters_in(player.location) - [player], argument)
    if opponent.nil?
      tell("You don't see them here.", player)
    elsif opponent.is_a?(Player) && !@configuration.pvp
      tell("You can't attack other players in this world.", player)
    elsif !reachable?(opponent)
      tell("#{opponent} is staring into the distance. That wouldn't be fair.", player)
    elsif player.target.equal?(opponent)
      tell("You are already fighting #{opponent}.", player)
    else
      start_fight(player, opponent)
    end
  end

  def start_fight(attacker, opponent)
    attacker.target = opponent
    opponent.target ||= attacker
    tell("You attack #{opponent}!", attacker)
    tell("#{attacker} attacks you!", opponent, style: "hurt")
    announce("#{attacker} attacks #{opponent}!", attacker.location, except: [attacker, opponent])
  end

  def health(player, _argument)
    tell("Your health is #{player.hitpoints} of #{player.max_hitpoints}.", player)
  end

  def fight(now)
    everyone.each do |character|
      look_for_a_fight(character, now) if character.is_a?(NonPlayerCharacter) && character.aggressive?
      if in_reach?(character, character.target)
        character.chases_at = nil if character.is_a?(NonPlayerCharacter)
      else
        next if character.target && chase(character, now)
        # Whoever is still being attacked, fights back.
        character.target = attacker_of(character)
        tell("You turn to #{character.target}.", character) if character.target
      end
      next if character.target.nil? || now < (character.next_blow_at || now)
      character.next_blow_at = now + BLOW_SECONDS
      strike(character, character.target, now)
    end
  end

  def look_for_a_fight(npc, now)
    prey = characters_in(npc.location).grep(Player).select { |p| reachable?(p) && !npc.leaves_alone?(p) } if npc.location && !npc.location.safe?
    return npc.attacks_at = nil if npc.target || prey.nil? || prey.empty?
    npc.attacks_at ||= now + NOTICE_SECONDS
    return if now < npc.attacks_at
    npc.attacks_at = nil
    start_fight(npc, prey.sample(random: @random))
  end

  # Goes after somebody who ran away. Returns whether that's still going on.
  def chase(npc, now)
    return false unless npc.is_a?(NonPlayerCharacter)
    prey = npc.target
    unless can_follow?(npc, prey)
      npc.chases_at = nil
      return false
    end
    npc.chases_at ||= now + CHASE_SECONDS
    return true if now < npc.chases_at
    npc.chases_at = nil
    move(npc, prey.location)
    tell("#{npc} has followed you!", prey, style: "hurt")
    npc.target = prey
    prey.target ||= npc
    true
  end

  def can_follow?(npc, prey)
    npc.follows? && npc.location && reachable?(prey) && prey.location && !prey.location.safe? &&
      npc.location.open_destinations.include?(prey.location.id) && attacker_of(npc).nil?
  end

  def strike(attacker, victim, now)
    if @random.rand >= HIT_CHANCE
      tell("You miss #{victim}.", attacker)
      tell("#{attacker} misses you.", victim)
      return
    end
    damage = [@random.rand(BLOW_DAMAGE) + attacker.damage - victim.protection, 1].max
    before = victim.hitpoints
    victim.hitpoints = [before - damage, 0].max
    tell("You hit #{victim} for #{damage}. #{condition(victim)}", attacker)
    tell("#{attacker} hits you for #{damage}. Your health is #{victim.hitpoints} of #{victim.max_hitpoints}.", victim, style: "hurt")
    return defeat(victim, attacker, now) if victim.hitpoints.zero?
    limit = victim.max_hitpoints * HURT
    suggest_food(victim) if victim.is_a?(Player) && before > limit && victim.hitpoints <= limit
  end

  def suggest_food(player)
    food = player.inventory.grep(Food).max_by(&:heals) or return
    tell("You are getting badly hurt. You could eat or drink something: #{food}.", player, style: "event")
  end

  def defeat(victim, attacker, now)
    everyone.each { |c| c.target = nil if c.target.equal?(victim) }
    victim.target = nil
    tell("You have defeated #{victim}!", attacker)
    tell("You are defeated by #{attacker}.", victim, style: "hurt")
    announce("#{attacker} has defeated #{victim}!", victim.location, except: [attacker, victim])
    return vanish(victim, now) unless victim.is_a?(Player)
    # Nobody gets to wear down an NPC by coming back again and again.
    attacker.hitpoints = attacker.max_hitpoints if attacker.is_a?(NonPlayerCharacter) && attacker_of(attacker).nil?
    wake_up(victim)
  end

  # Defeated players may lose something where they fell, and start again.
  def wake_up(player)
    if player.inventory.any? && @random.rand < @configuration.item_loss_chance
      item = player.inventory.sample(random: @random)
      transfer(item, player.inventory, player.location.items)
      tell("You lost something in the fight: #{item}.", player, style: "hurt")
      announce("#{player} leaves something behind: #{item}.", player.location, except: player)
    end
    player.hitpoints = player.max_hitpoints
    player.location = start_location
    player.came_from = nil
    tell("Everything goes dark. Some time later, you wake up.", player, style: "event")
    announce("#{player} wakes up here, looking confused.", player.location, except: player)
    describe_location(player)
  end

  def vanish(npc, now)
    npc.drops.each do |item, chance|
      next if @random.rand >= chance
      npc.location.items.push(make_copy(item.clone, "dropped/#{item.id}"))
      announce("#{npc} drops: #{item}.", npc.location)
    end
    npc.location = nil
    npc.next_move_at = npc.attacks_at = npc.chases_at = nil
    npc.returns_at = now + npc.respawn
  end

  def bring_back(npc, now)
    return if npc.returns_at.nil? || now < npc.returns_at
    npc.returns_at = nil
    npc.hitpoints = npc.max_hitpoints
    npc.location = npc.home
    announce("#{npc} appears.", npc.location)
  end

  def heal(character, now)
    if character.hitpoints >= character.max_hitpoints || character.location.nil? || fighting?(character)
      character.next_heal_at = nil
    elsif character.next_heal_at.nil?
      character.next_heal_at = now + @configuration.heal_seconds
    elsif now >= character.next_heal_at
      character.hitpoints += 1
      character.next_heal_at = now + @configuration.heal_seconds
      tell("You feel healthy again.", character) if character.hitpoints == character.max_hitpoints
    end
  end

  def fighting?(character)
    !character.target.nil? || !attacker_of(character).nil?
  end

  def attacker_of(character)
    everyone.find { |c| c.target.equal?(character) && in_reach?(c, character) }
  end

  def in_reach?(character, other)
    character.location && character.location.equal?(other&.location) && reachable?(character) && reachable?(other)
  end

  # Nobody gets hurt while their connection is down.
  def reachable?(character)
    !character.is_a?(Player) || (present?(character) && !character.client.nil?)
  end

  def everyone
    @configuration.npcs.values + @players.values
  end

  def condition(character)
    case character.hitpoints.fdiv(character.max_hitpoints)
    when 1.. then "#{character} looks unhurt."
    when 0.6.. then "#{character} has a few scratches."
    when 0.3.. then "#{character} is wounded."
    else "#{character} can barely stand."
    end
  end
end
