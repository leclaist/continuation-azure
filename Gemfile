source "https://rubygems.org"

gem "rails", "~> 8.1.3"

# json 3.x changed JSON.parse to accept only keyword options, but
# ActiveSupport::JSON.decode (used to decrypt session cookies) still calls it
# with a positional hash — breaking every request that carries an existing
# session cookie. Pin below 3 until Rails ships a compatible ActiveSupport.
gem "json", "< 3"

gem "propshaft"
# Development and test use SQLite. Production uses one Postgres database shared
# by the Fly and Azure deployments, so the visitor count and generated comments
# are the same on both sites and survive deploys and restarts.
gem "sqlite3", ">= 2.1"
gem "pg", "~> 1.6"
gem "puma", ">= 5.0"
gem "importmap-rails"
gem "turbo-rails"
gem "stimulus-rails"

gem "tzinfo-data", platforms: %i[ windows jruby ]

gem "bootsnap", require: false
gem "thruster", require: false

gem "google-apis-drive_v3"
gem "googleauth"
gem "anthropic"
gem "nokogiri"
gem "lograge"

group :development, :test do
  gem "dotenv-rails"
  gem "ostruct"
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"
  gem "bundler-audit", require: false
  gem "brakeman", require: false
  gem "rubocop-rails-omakase", require: false
end

group :development do
  gem "web-console"
end

group :test do
  gem "capybara"
  gem "cuprite"
end

# Auto-pinned by the weekly dependency update after bundle update tried to
# jump a major version. Review the new major and remove this pin when ready.
gem "prism", "< 2"
