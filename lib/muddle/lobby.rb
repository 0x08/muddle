require "digest"
require "logger"
require "securerandom"
require_relative "account"
require_relative "character/player"
require_relative "password"

# Everything around the game: accounts, logging in and choosing a character.
# Once somebody plays, their commands go to the engine.
#
# Like the engine, it knows nothing about networking and must be called from
# one place, one call at a time. A "client" is any object with deliver(event),
# close and closed?.
class Lobby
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

  # Runs slow work and then calls the block with the result, which is nil if
  # the work failed. The server replaces this to do the work in the background.
  attr_writer :background

  def initialize(engine, passwords: Password, clock: Time, max_accounts: 1000, logger: Logger.new($stdout))
    @engine = engine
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
  end

  def receive(client, message, now)
    return if @waiting.key?(client)
    account = @clients[client]
    if account.nil?
      receive_from_stranger(client, message, now)
    elsif in_game?(account)
      command(account, message["text"]) if message["type"] == "command"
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
    @engine.tick(now)
    @accounts.each_value do |account|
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

  # For people who forgot their password. Calls the block with the name of the
  # account and a new password, or with nil and an error.
  def reset_password(name, now)
    account = find_account(clean(name))
    return yield(nil, "There is no account with that name.") if account.nil?
    password = SecureRandom.alphanumeric(12)
    @background.call(-> { @passwords.create(password) }) do |hash|
      next yield(nil, "The server is too busy. Try again in a moment.") if hash.nil?
      account.password_hash = hash
      account.failed_logins = 0
      account.locked_until = nil
      # Whoever was logged in may not be the owner.
      if (client = account.client)
        @clients.delete(client)
        detach(account, now)
        say_goodbye(client, "Your password was reset. Please log in again.")
      end
      account.session = nil
      @accounts_changed = true
      @logger.info("password of account #{account.name} reset")
      yield account.name, password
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
    world = @engine.state
    accounts = @accounts.values.to_h do |account|
      account.characters.each do |character|
        character.inventory.each { |item| world["items"][item.key] = @engine.item_state(item, "character" => character.id) }
      end
      [account.name, account_state(account)]
    end
    { "accounts" => accounts }.merge(world)
  end

  def restore(state, now)
    (state["accounts"] || {}).each { |name, saved| restore_account(name, saved, now) }
    @engine.restore(state, characters.to_h { |c| [c.id, c] })
    @logger.info("restored the world with #{@accounts.length} account(s)")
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
    account = find_account(clean(name))
    password = clean(password)
    return refuse_login(client) if account.nil? || password.length > PASSWORD_LENGTH.max
    return refuse_locked(client) if locked?(account, now)

    work = -> { @passwords.matches?(password, account.password_hash) ? :correct : :wrong }
    process(client, work) do |result|
      if result == :wrong
        count_failure(account, now)
        next refuse_login(client)
      end
      account.failed_logins = 0
      attach(account, client, now)
      show_menu(account)
    end
  end

  def resume(client, token, now)
    session = digest(token)
    account = @accounts.each_value.find { |a| a.session == session }
    return refuse(client, "unknown_session", "Please log in again.") if account.nil?
    character = account.playing
    attach(account, client, now, token)
    character ? play(account, character) : show_menu(account)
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
    client.deliver(type: "welcome", account: account.name, token: token)
  end

  def touch(account)
    account.last_played = @clock.now.to_i
  end

  def detach(account, now)
    if in_game?(account)
      touch(account)
      @engine.disconnect(account.playing, now)
    end
    account.client = nil
    account.disconnected_at = now
    @logger.info("account #{account.name} disconnected")
  end

  # The menu, in which people choose a character

  def receive_in_menu(account, message, now)
    case message["type"]
    when "create" then create_character(account, message["name"])
    when "rename" then rename_character(account, message["name"], message["to"])
    when "play"
      character = account.find_character(message["name"])
      play(account, character) if character
    when "password" then change_password(account, message["current"], message["new"], now)
    when "logout" then log_out(account)
    end
  end

  def show_menu(account)
    account.client.deliver(
      type: "menu",
      characters: account.characters.map { |c| { name: c.name, location: c.location.name } },
      full: account.characters.size >= MAX_CHARACTERS,
    )
  end

  def create_character(account, name)
    name = clean(name)
    if account.characters.size >= MAX_CHARACTERS
      return refuse(account.client, "too_many_characters", "You can't have more than #{MAX_CHARACTERS} characters.")
    end
    return unless character_name_allowed?(account.client, name)
    character = Player.new(SecureRandom.hex(8), name, @engine.start_location)
    character.newcomer = true
    account.characters << character
    @accounts_changed = true
    @logger.info("account #{account.name} created character #{name}")
    show_menu(account)
  end

  def rename_character(account, name, new_name)
    character = account.find_character(name) or return
    new_name = clean(new_name)
    return unless character_name_allowed?(account.client, new_name, except: character)
    character.name = new_name
    @engine.renamed(character, name)
    @accounts_changed = true
    @logger.info("account #{account.name} renamed character #{name} to #{new_name}")
    show_menu(account)
  end

  def character_name_allowed?(client, name, except: nil)
    if !name.match?(NAME_PATTERN)
      refuse(client, "invalid_name", "A character name needs #{NAME_RULES}.")
      false
    elsif @engine.npc_named?(name) || (characters - [except]).any? { |c| fold(c.name) == fold(name) }
      refuse(client, "name_taken", "There already is someone called #{name}.")
      false
    else
      true
    end
  end

  def play(account, character)
    if @engine.full? && !@engine.present?(character) && !@engine.present?(account.playing)
      refuse(account.client, "full", "The world is full. Try again later.")
      return show_menu(account)
    end
    if account.playing && account.playing != character
      @engine.leave(account.playing)
    end
    account.playing = character
    account.client.deliver(type: "playing", name: character.name)
    touch(account)
    @engine.enter(character, account.client)
  end

  def command(account, text)
    @engine.command(account.playing, text)
    return if @engine.present?(account.playing)
    # They quit.
    touch(account)
    account.playing = nil
    show_menu(account)
  end

  def log_out(account)
    @engine.leave(account.playing) if account.playing
    client = account.client
    @clients.delete(client)
    account.playing = account.client = account.session = nil
    @logger.info("account #{account.name} logged out")
    say_goodbye(client, "You are logged out.")
  end

  def in_game?(account)
    !account.playing.nil? && !account.client.nil? && account.playing.client.equal?(account.client)
  end

  # Saving and restoring

  def account_state(account)
    {
      "password" => account.password_hash,
      "session" => account.session,
      "playing" => account.playing&.id,
      "last_played" => account.last_played,
      "characters" => account.characters.to_h do |c|
        [c.id, { "name" => c.name, "location" => c.location.id, "hitpoints" => c.hitpoints, "newcomer" => c.newcomer,
                 "title" => c.title, "notes" => c.notes.dup, "done" => c.done.dup, "present" => @engine.present?(c) }]
      end,
    }
  end

  def restore_account(name, saved, now)
    account = Account.new(name, saved["password"])
    account.session = saved["session"]
    account.last_played = saved["last_played"]
    account.disconnected_at = now # they get the usual time to reconnect
    (saved["characters"] || {}).each do |id, c|
      character = Player.new(id, c["name"], @engine.find_location(c["location"]) || @engine.start_location)
      character.hitpoints = (c["hitpoints"] || character.max_hitpoints).clamp(1, character.max_hitpoints)
      character.newcomer = c["newcomer"] || false
      character.title = c["title"]
      character.notes.concat(c["notes"] || [])
      character.done.concat(c["done"] || [])
      account.characters << character
      account.playing = character if id == saved["playing"]
      @engine.put_back(character, now) if c["present"]
    end
    @accounts[fold(name)] = account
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
