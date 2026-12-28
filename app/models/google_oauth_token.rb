# The Google OAuth token JSON of one grant, keyed "gmail" or "drive" (the `bin/pipeline setup --providers=` names).
# Shared by every Gmail connector. Read and written through GoogleOauthTokenRepository.
class GoogleOauthToken < ApplicationRecord
  encrypts :token
end
