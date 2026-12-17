require 'test_helper'

class EncryptionTest < ActiveSupport::TestCase

  test "encrypt_decrypt" do
    value = "This is a secret"
    salt = Random.new.bytes(16)
    encrypted_value = Encryption.encrypt_value(value, salt)
    decrypted_value = Encryption.decrypt_value(encrypted_value, salt)
    assert_equal decrypted_value, value, "Decrypted value should be the same"
  end

  test "decrypt value encrypted with legacy key" do
    value = "This is a secret"
    [100, 'hugo', 'a_master_password_longer_than_32_characters'].each do |salt|
      # Legacy key until Panorama 2.19.30: salt + secret_key_base, truncated to 32 bytes by jruby-openssl before 0.19
      legacy_key = "#{salt}#{Panorama::Application.config.secret_key_base}".byteslice(0, 32)
      legacy_encrypted = ActiveSupport::MessageEncryptor.new(legacy_key).encrypt_and_sign(value)
      assert_equal [value, true], Encryption.decrypt_value_with_legacy_info(legacy_encrypted, salt), "Legacy decryption for salt #{salt}"
      assert_equal value, Encryption.decrypt_value(legacy_encrypted, salt, allow_legacy: true)
      assert_raises(ActiveSupport::MessageEncryptor::InvalidMessage) { Encryption.decrypt_value(legacy_encrypted, salt) }
      assert Encryption.legacy_encrypted?(legacy_encrypted, salt)

      encrypted = Encryption.encrypt_value(value, salt)
      assert_equal [value, false], Encryption.decrypt_value_with_legacy_info(encrypted, salt), "Current decryption for salt #{salt}"
      assert_raises(ActiveSupport::MessageEncryptor::InvalidMessage) { ActiveSupport::MessageEncryptor.new(legacy_key).decrypt_and_verify(encrypted) }
    end
    assert_raises(ActiveSupport::MessageEncryptor::InvalidMessage) { Encryption.decrypt_value(Encryption.encrypt_value(value, 'salt1'), 'salt2') }

    # Current key by ActiveSupport::KeyGenerator
    key = ActiveSupport::KeyGenerator.new(Panorama::Application.config.secret_key_base).generate_key('hugo', ActiveSupport::MessageEncryptor.key_len)
    assert_equal value, ActiveSupport::MessageEncryptor.new(key).decrypt_and_verify(Encryption.encrypt_value(value, 'hugo')), 'Key by KeyGenerator'
  end

  test "jwt_key differs from encryption key for the same salt" do
    assert_equal 32, Encryption.jwt_key('hugo').bytesize
    assert_equal Encryption.jwt_key('hugo'), Encryption.jwt_key('hugo')
    assert_not_equal Encryption.jwt_key('hugo'), Encryption.jwt_key('otto')
    assert_not_equal Encryption.jwt_key('hugo'), Encryption.send(:encryption_key, 'hugo')
  end

  test "browser encryption with one-time nonce" do
    encrypted = Encryption.encrypt_browser_password('secret')
    assert_equal 'secret', Encryption.decrypt_browser_password(encrypted)
    assert_raises(PopupMessageException, 'Replay of the same encrypted value') { Encryption.decrypt_browser_password(encrypted) }

    assert_equal 'with:colon', Encryption.decrypt_browser_password(Encryption.encrypt_browser_password('with:colon')), 'Colon in secret'

    nonce = Encryption.new_browser_nonce
    assert_equal ['user', 'pw'], Encryption.decrypt_browser_values(Encryption.encrypt_browser_password('user', nonce: nonce),
                                                                    Encryption.encrypt_browser_password('pw',   nonce: nonce))

    assert_raises(PopupMessageException, 'Different nonces in one request') do
      Encryption.decrypt_browser_values(Encryption.encrypt_browser_password('user'), Encryption.encrypt_browser_password('pw'))
    end

    assert_raises(PopupMessageException, 'Nonce not issued by server') do
      Encryption.decrypt_browser_password(Encryption.encrypt_browser_password('secret', nonce: SecureRandom.hex(16)))
    end

    encrypted = Encryption.encrypt_browser_password('secret')
    travel(Encryption::BROWSER_NONCE_TTL + 1.second) do
      assert_raises(PopupMessageException, 'Expired nonce') { Encryption.decrypt_browser_password(encrypted) }
    end
  end

  test "ssh keys" do
    assert_nothing_raised do
      Encryption.ssh_public_key
    end
  end
end
