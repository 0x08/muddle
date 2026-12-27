require "openssl"
require "securerandom"

# Turns passwords into salted scrypt hashes. A hash can't be turned back into
# the password, and is deliberately slow (0.4 s) and memory hungry to guess.
module Password
  COST = 32_768
  BLOCK_SIZE = 8
  PARALLELISM = 3
  LENGTH = 32

  module_function

  # The settings are part of the result, so they can be raised later without
  # breaking existing passwords.
  def create(password)
    salt = SecureRandom.bytes(16)
    hash = scrypt(password, salt, COST, BLOCK_SIZE, PARALLELISM, LENGTH)
    ["scrypt", COST, BLOCK_SIZE, PARALLELISM, encode(salt), encode(hash)].join("$")
  end

  def matches?(password, stored)
    _, cost, block_size, parallelism, salt, hash = stored.split("$")
    hash = hash.unpack1("m0")
    actual = scrypt(password, salt.unpack1("m0"), cost.to_i, block_size.to_i, parallelism.to_i, hash.bytesize)
    OpenSSL.fixed_length_secure_compare(actual, hash)
  end

  def scrypt(password, salt, cost, block_size, parallelism, length)
    OpenSSL::KDF.scrypt(password, salt: salt, N: cost, r: block_size, p: parallelism, length: length)
  end

  def encode(bytes)
    [bytes].pack("m0")
  end
end
