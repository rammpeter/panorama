require 'openssl'
require 'base64'

class Encryption
  attr_reader :ssh_public_key

  public

  @@instance = nil
  @@instance_mutex = Mutex.new
  # @return [Encryption] The singleton instance
  def self.get_instance
    if @@instance == nil
      @@instance_mutex.synchronize do
        # Check again inside the mutex, another thread may have created the instance meanwhile.
        # Otherwise a second RSA key pair would replace the first one and logins with the first public key would fail.
        @@instance = Encryption.new if @@instance.nil?
      end
    end
    @@instance
  end

  # Client-spezifisches Verschlüsseln eines Wertes, Teil des secret liegt client-spezifisch als encrypted cookie im Browser des Clients
  # @param raw_value [Object] the value to encrypt
  # @param salt [String, Integer] client salt from cookie or Panorama master password
  # @return [String] the encrypted value
  def self.encrypt_value(raw_value, salt)
    ActiveSupport::MessageEncryptor.new(encryption_key(salt)).encrypt_and_sign(raw_value)
  end

  # Client specific decryption of value,  part of the key is located client specific as encrypted cookie in the browser of the client
  # @param encrypted_value [String] the value encrypted by encrypt_value
  # @param salt [String, Integer] client salt from cookie or Panorama master password
  # @param allow_legacy [Boolean] decrypt also values encrypted with the legacy key.
  #   Never allow this for values that must not be forgeable by the client (like the client_key cookie),
  #   because the legacy key consists only of the salt if the salt has 32 or more characters (like the client_salt cookie)
  # @return [Object] the decrypted value
  def self.decrypt_value(encrypted_value, salt, allow_legacy: false)
    if allow_legacy
      decrypt_value_with_legacy_info(encrypted_value, salt)[0]
    else
      ActiveSupport::MessageEncryptor.new(encryption_key(salt)).decrypt_and_verify(encrypted_value)
    end
  end

  # Decrypt the value and tell if it was encrypted with the legacy key and should be encrypted again with encrypt_value
  # Use only if the salt is not controlled by the client (e.g. Panorama master password) or if a forged value does not harm
  # @return [Array] [decrypted value, true if encrypted with legacy key]
  def self.decrypt_value_with_legacy_info(encrypted_value, salt)
    begin
      return [ActiveSupport::MessageEncryptor.new(encryption_key(salt)).decrypt_and_verify(encrypted_value), false]
    rescue ActiveSupport::MessageEncryptor::InvalidMessage, ActiveSupport::MessageVerifier::InvalidSignature
      # try legacy key below
    end
    [ActiveSupport::MessageEncryptor.new(legacy_encryption_key(salt)).decrypt_and_verify(encrypted_value), true]
  end

  # Is the value encrypted with the legacy key, so it should be encrypted again with encrypt_value?
  def self.legacy_encrypted?(encrypted_value, salt)
    decrypt_value_with_legacy_info(encrypted_value, salt)[1]
  end

  # Key for signing the admin JWT, derived from secret_key_base and client salt by ActiveSupport::KeyGenerator
  # The prefix ensures that the key differs from the encryption key for the same client salt
  # @param salt [String, Integer] client salt from cookie
  # @return [String] the binary key
  def self.jwt_key(salt)
    encryption_key("admin_jwt:#{salt}")
  end

  def self.ssh_public_key
    self.get_instance.ssh_public_key
  end

  # The browser encrypts "#{nonce}:#{secret}" with the RSA public key.
  # The nonce is issued by new_browser_nonce immediately before encryption and can be used only once,
  # so a captured encrypted value can't be replayed to log on with the secret.
  BROWSER_NONCE_TTL       = 5.minutes                                           # Time between issue of nonce and the request using it
  BROWSER_NONCE_MAX_COUNT = 10_000                                              # Limit memory usage for nonces issued but never used

  # Issue a new one-time nonce for encryption of secrets in the browser
  # @return [String] the nonce
  def self.new_browser_nonce
    self.get_instance.new_browser_nonce_internal
  end

  # Encrypt the same way the browser does, only used for test
  # @param [String] native_password The password
  # @param [String] nonce The nonce from new_browser_nonce, a new nonce is issued if not given
  # @return [String] The encrypted password
  def self.encrypt_browser_password(native_password, nonce: nil)
    self.get_instance.encrypt_browser_password_internal(native_password, nonce || new_browser_nonce)
  end

  # Decrypt one secret encrypted by the browser and consume its nonce
  # @param [String] encrypted_password The encrypted value in base64
  # @return [String] the decrypted password
  def self.decrypt_browser_password(encrypted_password)
    decrypt_browser_values(encrypted_password)[0]
  end

  # Decrypt several secrets encrypted by the browser for the same request with the same nonce, the nonce is consumed
  # @param [Array<String>] encrypted_values The encrypted values in base64
  # @return [Array<String>] the decrypted values
  def self.decrypt_browser_values(*encrypted_values)
    self.get_instance.decrypt_browser_values_internal(encrypted_values)
  end

  # @return [String] the nonce
  def new_browser_nonce_internal
    nonce = SecureRandom.hex(16)
    @browser_nonces_mutex.synchronize do
      if @browser_nonces.count >= BROWSER_NONCE_MAX_COUNT
        now = Time.now
        @browser_nonces.delete_if { |_nonce, expires_at| expires_at < now }
        @browser_nonces.shift while @browser_nonces.count >= BROWSER_NONCE_MAX_COUNT # Remove the oldest, Hash keeps the insertion order
      end
      @browser_nonces[nonce] = Time.now + BROWSER_NONCE_TTL
    end
    nonce
  end

  # Encrypt pasword by RSA, only used for test
  # @param [String] native_password The password
  # @param [String] nonce The one-time nonce
  # @return [String] the encrypted password
  def encrypt_browser_password_internal(native_password, nonce)
    public_key = OpenSSL::PKey::RSA.new(@ssh_public_key)
    encrypted_data = public_key.public_encrypt("#{nonce}:#{native_password}", OpenSSL::PKey::RSA::PKCS1_OAEP_PADDING)
    Base64.strict_encode64(encrypted_data)
  end

  # Decrypt RSA encrypted values, check and consume the nonce
  # @param [Array<String>] encrypted_values The encrypted values in base64
  # @return [Array<String>] the decrypted values
  def decrypt_browser_values_internal(encrypted_values)
    raise "Encryption.decrypt_browser_values_internal: no encrypted value given" if encrypted_values.empty? || encrypted_values.any?(&:nil?)
    private_key = OpenSSL::PKey::RSA.new(@ssh_private_key)
    nonces = []
    values = encrypted_values.map do |encrypted_value|
      # Use the default OpenSSL::PKey::RSA::PKCS1_OAEP_PADDING which is corresponding with 'RSAES-OAEP' in forge.encrypt
      nonce, value = private_key.private_decrypt(Base64.strict_decode64(encrypted_value), OpenSSL::PKey::RSA::PKCS1_OAEP_PADDING).split(':', 2)
      nonces << nonce
      value
    end
    # Consume the nonce also if the values are not valid, so a request can never be repeated
    nonce_valid = nonces.uniq.count == 1 && consume_browser_nonce(nonces[0])
    if !nonce_valid || values.any?(&:nil?)
      raise PopupMessageException.new("Your login request has expired or was already used.\nPlease try again.")
    end
    values
  end

  private

  # Remove the nonce, so it can't be used again
  # @param [String] nonce
  # @return [TrueClass, FalseClass] true if the nonce was issued and not yet expired or used
  def consume_browser_nonce(nonce)
    expires_at = @browser_nonces_mutex.synchronize { @browser_nonces.delete(nonce) }
    !expires_at.nil? && expires_at >= Time.now
  end

  public

  private

  # Key for the cipher of MessageEncryptor derived from secret_key_base and salt by ActiveSupport::KeyGenerator (PBKDF2)
  # The derived keys are cached per salt, because PBKDF2 is expensive by intention and decryption is done for nearly each request
  def self.encryption_key(salt)
    @@key_generator_mutex.synchronize do
      if @@key_generator.nil? || @@key_generator_secret != Panorama::Application.config.secret_key_base
        @@key_generator_secret = Panorama::Application.config.secret_key_base
        @@key_generator = ActiveSupport::CachingKeyGenerator.new(ActiveSupport::KeyGenerator.new(@@key_generator_secret))
      end
    end
    @@key_generator.generate_key(salt.to_s, ActiveSupport::MessageEncryptor.key_len)
  end
  @@key_generator         = nil
  @@key_generator_secret  = nil
  @@key_generator_mutex   = Mutex.new

  # Legacy key used until Panorama 2.19.30: salt + secret_key_base, truncated to 32 bytes by jruby-openssl before 0.19
  # Only for decryption of values that are not yet encrypted again with encryption_key
  def self.legacy_encryption_key(salt)
    "#{salt}#{Panorama::Application.config.secret_key_base}".byteslice(0, 32)
  end

  def initialize
    @browser_nonces       = {}                                                  # nonce => expires_at, lives as long as the RSA key pair
    @browser_nonces_mutex = Mutex.new
    generate_ssh_keys
  end

  def generate_ssh_keys
    key = OpenSSL::PKey::RSA.new(2048)

    # Format the public key for SSH authorized_keys
    public_key = OpenSSL::PKey::RSA.new(key.public_key.to_s) # Create a new RSA object
    @ssh_public_key = public_key.to_pem # Get PEM format

    # Private key in PEM format
    @ssh_private_key = key.to_pem
  end
end