# GH #268: the Google OAuth token (Gmail, Drive) moves from token files into an encrypted table, one row per key.
class CreateGoogleOauthTokens < ActiveRecord::Migration[8.1]
  def change
    create_table :google_oauth_tokens do |t|
      t.string :key, null: false
      t.text :token, null: false

      t.timestamps
    end
    add_index :google_oauth_tokens, :key, unique: true
  end
end
