# Somebody who can log in. An account owns characters, of which at most one is
# in the world at any time.
class Account
  attr_reader :name, :characters
  attr_accessor :password_hash
  # The connected client, or nil while nobody is connected.
  attr_accessor :client, :disconnected_at
  # Digest of the token with which a browser can reconnect without a password.
  attr_accessor :session
  # The character being played. It stays set when the connection is lost, so
  # that reconnecting continues the game.
  attr_accessor :playing
  # When somebody last played, in seconds since 1970, or nil.
  attr_accessor :last_played
  # Whether the administrator keeps them out.
  attr_accessor :blocked
  attr_accessor :failed_logins, :locked_until

  def initialize(name, password_hash)
    @name = name
    @password_hash = password_hash
    @characters = []
    @blocked = false
    @failed_logins = 0
    @locked_until = nil
  end

  def find_character(name)
    @characters.find { |c| c.name == name }
  end
end
