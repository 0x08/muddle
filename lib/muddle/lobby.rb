require "digest"
require "logger"
require "securerandom"
require_relative "account"
require_relative "administration"
require_relative "character/player"
require_relative "password"
require_relative "persona"

# Everything around the game: accounts, logging in and choosing a character and
# a world. Once somebody plays, their commands go to the engine of that world.
#
# Like the engines, it knows nothing about networking and must be called from
# one place, one call at a time. A "client" is any object with deliver(event),
# close and closed?.
class Lobby
  include Administration

  NAME_PATTERN = /\A\p{L}[\p{L}\p{N}_-]{1,19}\z/
  NAME_RULES = "2 to 20 letters, digits, - or _, starting with a letter".freeze
  PASSWORD_LENGTH = 8..200
  MAX_CHARACTERS = 5
  # How long a browser can reconnect without the password.
  SESSION_SECONDS = 12 * 60 * 60
  MAX_FAILED_LOGINS = 5
  LOCK_SECONDS = 60
  # New accounts from one address in a day.
  MAX_NEW_ACCOUNTS = 5
  DAY_SECONDS = 24 * 60 * 60
  RECENT_SECONDS = 7 * 24 * 60 * 60
  # Whoever does nothing for this long has probably left the game open.
  IDLE_SECONDS = 5 * 60

  # Runs slow work and then calls the block with the result, which is nil if
  # the work failed. The server replaces this to do the work in the background.
  attr_writer :background

  # Takes the engine of every world.
  def initialize(engines, passwords: Password, clock: Time, max_accounts: 1000, logger: Logger.new($stdout))
    @worlds = Array(engines).to_h { |engine| [engine.id, engine] }
    @absent_worlds = {} # id => what was saved of worlds that aren't running now
    @bugs = []
    @worlds.each_value { |world| world.bugs = @bugs }
    @passwords = passwords
    @clock = clock
    @max_accounts = max_accounts
    @registrations = [] # [address, time] of accounts created in the past day
    @logger = logger
    @background = ->(work, &done) { done.call(work.call) }
    @accounts = {} # folded name => Account
    @clients = {}.compare_by_identity # client => Account
    @waiting = {}.compare_by_identity # clients whose password is being processed
    @accounts_changed = false
    @last_tick = nil
  end

  def receive(client, message, now)
    return if @waiting.key?(client)
    account = @clients[client]
    account.active_at = now if account
    if account.nil?
      receive_from_stranger(client, message, now)
    elsif in_game?(account)
      case message["type"]
      when "command" then command(account, message["text"])
      when "travel" then travel(account, message["world"])
      end
    else
      receive_in_menu(account, message, now)
    end
  end

  def disconnect(client, now)
    account = @clients.delete(client)
    detach(account, now) if account
  end

  # Lets time pass; called regularly by the game loop.
  def tick(now)
    @worlds.each_value { |world| tick_world(world, now) }
    passed = now - (@last_tick || now)
    @last_tick = now
    @accounts.each_value do |account|
      account.playing.played += passed if in_game?(account) && active?(account, now)
      # Once an hour is enough for those who play for days on end.
      touch(account) if in_game?(account) && @clock.now.to_i - account.last_played >= 3600
      next if account.session.nil? || account.client || now - account.disconnected_at < SESSION_SECONDS
      account.session = nil
    end
  end

  def shutdown
    @clients.each_key do |client|
      client.deliver(type: "message", style: "system", text: "The world is restarting. Hold on...")
      client.close
    end
  end

  # How many people are playing now, and how many have in the past 7 days.
  def statistics
    since = @clock.now.to_i - RECENT_SECONDS
    {
      online: @accounts.each_value.count { |a| in_game?(a) },
      recent: @accounts.each_value.count { |a| in_game?(a) || (a.last_played && a.last_played > since) },
    }
  end

  # Tells, once, whether accounts have changed in a way that nobody would want
  # to lose in a crash.
  def accounts_changed?
    @accounts_changed.tap { @accounts_changed = false }
  end

  # Everything that must survive a restart, as plain hashes and strings.
  def state
    worlds = @worlds.transform_values(&:state)
    characters.flat_map { |c| c.players.values }.each do |player|
      items = worlds[player.world.id]["items"]
      player.inventory.each { |item| items[item.key] = player.world.item_state(item, "character" => player.id) }
    end
    accounts = @accounts.values.to_h { |account| [account.name, account_state(account)] }
    { "accounts" => accounts, "worlds" => worlds.merge(@absent_worlds), "bugs" => @bugs.map(&:dup) }
  end

  def restore(state, now)
    state = upgrade(state) unless state.key?("worlds")
    saved, @absent_worlds = state["worlds"].partition { |id, _| @worlds.key?(id) }.map(&:to_h)
    if saved.empty? && @absent_worlds.any?
      raise "The saved worlds (#{@absent_worlds.keys.join(", ")}) aren't among these: #{@worlds.keys.join(", ")}"
    end
    @absent_worlds.each_key { |id| @logger.warn("world #{id} isn't here; what was saved of it is kept") }
    (state["accounts"] || {}).each { |name, account| restore_account(name, account, now) }
    @bugs.replace(state["bugs"] || [])
    saved.each { |id, world| @worlds[id].restore(world, characters.filter_map { |c| c.players[id] }.to_h { |p| [p.id, p] }) }
    @logger.info("restored #{saved.size} world(s) with #{@accounts.length} account(s)")
  end

  private

  # Accounts

  def receive_from_stranger(client, message, now)
    case message["type"]
    when "register" then register(client, message["account"], message["password"], now)
    when "login" then log_in(client, message["account"], message["password"], now)
    when "resume" then resume(client, message["token"], now)
    end
  end

  def register(client, name, password, now)
    name = clean(name)
    password = clean(password)
    if !name.match?(NAME_PATTERN)
      return refuse(client, "invalid_name", "An account name needs #{NAME_RULES}.")
    elsif !PASSWORD_LENGTH.cover?(password.length)
      return refuse_new_password(client)
    elsif find_account(name)
      return refuse_taken_account(client)
    end
    return if registration_refused?(client, now)

    process(client, -> { @passwords.create(password) }) do |hash|
      # Somebody else may have been quicker in the meantime.
      next refuse_taken_account(client) if find_account(name)
      next if registration_refused?(client, now)
      @registrations << [client.address, now]
      account = Account.new(name, hash)
      account.created = @clock.now.to_i
      @accounts[fold(name)] = account
      @accounts_changed = true
      @logger.info("account #{name} created")
      attach(account, client, now)
      show_menu(account)
    end
  end

  def registration_refused?(client, now)
    @registrations.reject! { |_, time| now - time >= DAY_SECONDS }
    if @accounts.size >= @max_accounts
      refuse(client, "no_new_accounts", "This world doesn't accept new accounts at the moment.")
    elsif client.address && @registrations.count { |address, _| address == client.address } >= MAX_NEW_ACCOUNTS
      @logger.warn("too many new accounts from #{client.address}")
      refuse(client, "too_many_accounts", "Too many new accounts from your network. Try again tomorrow.")
    else
      return false
    end
    true
  end

  def log_in(client, name, password, now)
    name = clean(name)
    account = find_account(name)
    password = clean(password)
    return refuse_login(client) if account.nil? || password.length > PASSWORD_LENGTH.max
    return refuse_locked(client) if locked?(account, now)

    work = -> { @passwords.matches?(password, account.password_hash) ? :correct : :wrong }
    process(client, work) do |result|
      if result == :wrong
        count_failure(account, now)
        next refuse_login(client)
      end
      # Deleted in the meantime.
      next refuse_login(client) unless find_account(name).equal?(account)
      next refuse(client, "blocked", "This account is blocked.") if account.blocked
      account.failed_logins = 0
      attach(account, client, now)
      show_menu(account)
    end
  end

  def resume(client, token, now)
    session = digest(token)
    account = @accounts.each_value.find { |a| a.session == session }
    return refuse(client, "unknown_session", "Please log in again.") if account.nil?
    player = account.playing
    attach(account, client, now, token)
    player ? play(account, player) : show_menu(account)
  end

  # Handles a password without keeping the game waiting.
  def process(client, work)
    @waiting[client] = true
    @background.call(work) do |result|
      @waiting.delete(client)
      next if client.closed?
      next refuse(client, "busy", "The server is too busy. Try again in a moment.") if result.nil?
      yield result
    end
  end

  def change_password(account, current, new, now)
    client = account.client
    current = clean(current)
    new = clean(new)
    return refuse_new_password(client) unless PASSWORD_LENGTH.cover?(new.length)
    return refuse_locked(client) if locked?(account, now)

    work = -> do
      next :wrong if current.length > PASSWORD_LENGTH.max || !@passwords.matches?(current, account.password_hash)
      @passwords.create(new)
    end
    process(client, work) do |result|
      if result == :wrong
        count_failure(account, now)
        next refuse(client, "wrong_password", "Your current password isn't right.")
      end
      account.failed_logins = 0
      account.password_hash = result
      @accounts_changed = true
      @logger.info("account #{account.name} changed its password")
      client.deliver(type: "password_changed", text: "Your password is changed.")
    end
  end

  def locked?(account, now)
    account.locked_until && now < account.locked_until
  end

  def count_failure(account, now)
    account.failed_logins += 1
    return if account.failed_logins < MAX_FAILED_LOGINS
    account.failed_logins = 0
    account.locked_until = now + LOCK_SECONDS
    @logger.warn("account #{account.name} locked after too many failed logins")
  end

  # Connects a client to an account, instead of any earlier one.
  def attach(account, client, now, token = SecureRandom.urlsafe_base64(24))
    if (previous = account.client)
      @clients.delete(previous)
      detach(account, now)
      say_goodbye(previous, "You logged in from somewhere else.")
    end
    account.client = client
    account.disconnected_at = nil
    account.session = digest(token)
    @clients[client] = account
    @logger.info("account #{account.name} connected")
    client.deliver(type: "welcome", account: account.name, token: token, worlds: describe_worlds)
  end

  def touch(account)
    account.last_played = @clock.now.to_i
  end

  def detach(account, now)
    if in_game?(account)
      touch(account)
      account.playing.world.disconnect(account.playing, now)
    end
    account.client = nil
    account.disconnected_at = now
    @logger.info("account #{account.name} disconnected")
  end

  # The menu, in which people choose a character and a world

  def receive_in_menu(account, message, now)
    case message["type"]
    when "create" then create_character(account, message["name"])
    when "rename" then rename_character(account, message["name"], message["to"])
    when "play"
      character = account.find_character(message["name"])
      enter_world(account, character, message["world"]) if character
    when "password" then change_password(account, message["current"], message["new"], now)
    when "logout" then log_out(account)
    end
  end

  def describe_worlds
    @worlds.each_value.map { |w| { id: w.id, name: w.name, summary: w.summary, online: w.online } }
  end

  def show_menu(account)
    account.client.deliver(
      type: "menu",
      worlds: describe_worlds,
      characters: account.characters.map do |c|
        been = c.players.reject { |_, player| player.newcomer }
        { name: c.name, last: c.last_world, places: been.transform_values { |player| player.location.name } }
      end,
      full: account.characters.size >= MAX_CHARACTERS,
    )
  end

  def create_character(account, name)
    name = clean(name)
    if account.characters.size >= MAX_CHARACTERS
      return refuse(account.client, "too_many_characters", "You can't have more than #{MAX_CHARACTERS} characters.")
    end
    return unless character_name_allowed?(account.client, name)
    account.characters << Persona.new(SecureRandom.hex(8), name)
    @accounts_changed = true
    @logger.info("account #{account.name} created character #{name}")
    show_menu(account)
  end

  def rename_character(account, name, new_name)
    character = account.find_character(name) or return
    new_name = clean(new_name)
    return unless character_name_allowed?(account.client, new_name, except: character)
    character.name = new_name
    character.players.each_value { |player| player.world.renamed(player, name) }
    @accounts_changed = true
    @logger.info("account #{account.name} renamed character #{name} to #{new_name}")
    show_menu(account)
  end

  def character_name_allowed?(client, name, except: nil)
    if !name.match?(NAME_PATTERN)
      refuse(client, "invalid_name", "A character name needs #{NAME_RULES}.")
      false
    elsif @worlds.each_value.any? { |world| world.npc_named?(name) } || (characters - [except]).any? { |c| fold(c.name) == fold(name) }
      refuse(client, "name_taken", "There already is someone called #{name}.")
      false
    else
      true
    end
  end

  # Without the id of a world, it's the one where the character was before.
  def enter_world(account, character, id)
    world = id.nil? ? @worlds[character.last_world] || @worlds.values.first : @worlds[id]
    if world.nil?
      refuse(account.client, "unknown_world", "That world isn't here any more.")
      return show_menu(account)
    end
    play(account, character.players[world.id] || arrive(character, world))
  end

  # Takes the character that somebody is playing to another world. If that's
  # impossible, they stay where they are.
  def travel(account, id)
    current = account.playing
    character = account.characters.find { |c| c.id == current.id }
    world = @worlds[id]
    return if world.equal?(current.world)
    if world.nil?
      refuse(account.client, "unknown_world", "That world isn't here any more.")
    elsif world.full? && !world.present?(character.players[id])
      refuse(account.client, "full", "#{world.name} is full. Try again later.")
    else
      return enter_world(account, character, id)
    end
    account.client.deliver(type: "playing", name: current.name, world: current.world.id)
  end

  # A character's first time in a world.
  def arrive(character, world)
    player = Player.new(character.id, character.name, world.start_location)
    player.world = world
    player.newcomer = true
    character.players[world.id] = player
  end

  def play(account, player)
    world = player.world
    makes_room = account.playing&.world.equal?(world) && world.present?(account.playing)
    if world.full? && !world.present?(player) && !makes_room
      refuse(account.client, "full", "The world is full. Try again later.")
      return show_menu(account)
    end
    leave_world(account) unless account.playing.equal?(player)
    account.playing = player
    account.characters.find { |c| c.id == player.id }.last_world = world.id
    account.client.deliver(type: "playing", name: player.name, world: world.id)
    touch(account)
    world.enter(player, account.client)
  end

  def leave_world(account)
    account.playing.world.leave(account.playing) if account.playing
  end

  # A mistake in one world shouldn't stop the others.
  def tick_world(world, now)
    world.tick(now)
  rescue => e
    @logger.error("world #{world.id} failed: #{e.full_message(highlight: false)}")
  end

  def command(account, text)
    world = account.playing.world
    world.command(account.playing, text)
    return if world.present?(account.playing)
    # They quit.
    touch(account)
    account.playing = nil
    show_menu(account)
  end

  def log_out(account)
    leave_world(account)
    client = account.client
    @clients.delete(client)
    account.playing = account.client = account.session = nil
    @logger.info("account #{account.name} logged out")
    say_goodbye(client, "You are logged out.")
  end

  def in_game?(account)
    !account.playing.nil? && !account.client.nil? && account.playing.client.equal?(account.client)
  end

  def active?(account, now)
    !account.active_at.nil? && now - account.active_at < IDLE_SECONDS
  end

  # Saving and restoring

  def account_state(account)
    {
      "password" => account.password_hash,
      "session" => account.session,
      "playing" => (account.playing && { "character" => account.playing.id, "world" => account.playing.world.id }),
      "created" => account.created,
      "last_played" => account.last_played,
      "blocked" => account.blocked,
      "characters" => account.characters.to_h do |c|
        [c.id, { "name" => c.name, "last_world" => c.last_world,
                 "worlds" => c.players.transform_values { |player| player_state(player) }.merge(c.absent) }]
      end,
    }
  end

  def player_state(player)
    { "location" => player.location.id, "hitpoints" => player.hitpoints, "newcomer" => player.newcomer,
      "title" => player.title, "notes" => player.notes.dup, "done" => player.done.dup, "played" => player.played.round,
      "present" => player.world.present?(player) }
  end

  def restore_account(name, saved, now)
    account = Account.new(name, saved["password"])
    account.session = saved["session"]
    account.created = saved["created"]
    account.last_played = saved["last_played"]
    account.blocked = saved["blocked"] || false
    account.disconnected_at = now # they get the usual time to reconnect
    (saved["characters"] || {}).each do |id, c|
      character = Persona.new(id, c["name"])
      character.last_world = c["last_world"]
      (c["worlds"] || {}).each do |world_id, player|
        if (world = @worlds[world_id])
          character.players[world_id] = restore_player(character, world, player, now)
        else
          character.absent[world_id] = player
        end
      end
      account.characters << character
    end
    if (playing = saved["playing"])
      account.playing = account.characters.find { |c| c.id == playing["character"] }&.players&.[](playing["world"])
    end
    @accounts[fold(name)] = account
  end

  def restore_player(character, world, saved, now)
    player = Player.new(character.id, character.name, world.find_location(saved["location"]) || world.start_location)
    player.world = world
    player.hitpoints = (saved["hitpoints"] || player.max_hitpoints).clamp(1, player.max_hitpoints)
    player.newcomer = saved["newcomer"] || false
    player.title = saved["title"]
    player.played = saved["played"] || 0
    player.notes.concat(saved["notes"] || [])
    player.done.concat(saved["done"] || [])
    world.put_back(player, now) if saved["present"]
    player
  end

  # From before several worlds were possible, when a character was in the only
  # one there was: the one that has its NPCs.
  def upgrade(state)
    npcs = state["npcs"] || {}
    world = @worlds.each_value.find { |w| w.knows_any?(npcs) } || @worlds.values.first
    accounts = (state["accounts"] || {}).transform_values do |account|
      characters = (account["characters"] || {}).transform_values do |c|
        { "name" => c["name"], "last_world" => world.id, "worlds" => { world.id => c.except("name") } }
      end
      playing = account["playing"] && { "character" => account["playing"], "world" => world.id }
      account.merge("characters" => characters, "playing" => playing)
    end
    bugs = (state["bugs"] || []).map { |bug| { "world" => world.id }.merge(bug) }
    @logger.info("moving what was saved to world #{world.id}")
    { "accounts" => accounts, "worlds" => { world.id => state.slice("npcs", "items") }, "bugs" => bugs }
  end

  # Helpers

  def characters
    @accounts.each_value.flat_map(&:characters)
  end

  def find_account(name)
    @accounts[fold(name)]
  end

  def fold(name)
    name.downcase(:fold)
  end

  # The same text can be typed in different ways, e.g. é as one or two parts.
  def clean(text)
    text.is_a?(String) && text.valid_encoding? ? text.unicode_normalize(:nfc) : ""
  end

  # Only digests of tokens are kept, so that reading the saved world isn't
  # enough to take over a session.
  def digest(token)
    Digest::SHA256.hexdigest(token.to_s)
  end

  def refuse(client, code, text)
    client.deliver(type: "error", code: code, text: text)
  end

  def refuse_login(client)
    refuse(client, "login_failed", "That account name and password don't match.")
  end

  def refuse_locked(client)
    refuse(client, "locked", "Too many failed attempts. Try again in a minute.")
  end

  def refuse_new_password(client)
    refuse(client, "invalid_password", "A password needs at least #{PASSWORD_LENGTH.min} characters (and at most #{PASSWORD_LENGTH.max}).")
  end

  def refuse_taken_account(client)
    refuse(client, "name_taken", "That account name is taken.")
  end

  def say_goodbye(client, text)
    client.deliver(type: "closed", text: text)
    client.close
  end
end
