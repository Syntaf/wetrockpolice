# frozen_string_literal: true

require 'test_helper'

# Capybara 3.40 resets Chrome between tests with
# Storage.clearDataForOrigin(origin: '*'). Newer Chrome (158 locally, and
# CI's runners since ~2026-12-02) rejects '*' as "not a valid URL", so every
# system test errored in teardown and localStorage (the remembered rain
# gauge) leaked from one test into the next. Clear the app server's own
# origin instead, which is the only one the tests ever load.
module ChromeStorageResetFix
  private

  def execute_cdp(cmd, params = {})
    return super unless cmd == 'Storage.clearDataForOrigin' && params[:origin] == '*'

    origin = Capybara.current_session.server&.base_url
    super(cmd, params.merge(origin: origin)) if origin
  end
end
Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeStorageResetFix)

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  # Headless: CI runners have no display, and a visible browser window is
  # noise locally too. selenium-manager (bundled with selenium-webdriver 4.x)
  # resolves a matching chromedriver on its own -- no webdrivers gem needed.
  driven_by :selenium, using: :headless_chrome, screen_size: [1400, 1400]

  # Guard against a silently meaningless run. When public/assets/.manifest.json
  # exists, Propshaft switches to its static resolver and serves that
  # precompiled copy instead of the live app/assets/builds output -- so a
  # system test would exercise whatever `assets:precompile` last wrote,
  # possibly months old, and stay green through a genuinely broken bundle.
  # (Found the hard way: a sabotaged bundle still passed.) public/assets is
  # gitignored, so CI's clean checkout never trips this; it is purely a local
  # footgun, and a loud failure beats a lying green.
  # The watched-area page asks Open-Meteo (from the browser, so WebMock can't
  # see it) for modeled rain, and uses it when it's newer than the gauge's.
  # Left live, real weather decides the tiles: Red Rock's "long dry" fixture
  # read "1 day" after the 2026-12-04 storm. Blocked, the page falls back to
  # gauge data alone, exactly as it does when Open-Meteo is down.
  setup do
    page.driver.browser.execute_cdp('Network.enable')
    page.driver.browser.execute_cdp('Network.setBlockedURLs', urls: ['*open-meteo.com*'])
  end

  # The Synoptic fixture (recorded July 2026), every timestamp moved forward
  # so its newest reading is this hour: a gauge that's reporting right now.
  # Unshifted, the page reads it as a gauge that stopped reporting.
  def recent_synoptic_fixture
    data = JSON.parse(file_fixture('synoptic_timeseries.json').read)
    observations = data.dig('STATION', 0, 'OBSERVATIONS')
    times = observations['date_time'].map { |time| Time.iso8601(time) }
    shift = Time.current.utc.beginning_of_hour - times.last
    observations['date_time'] = times.map { |time| (time + shift).utc.iso8601 }
    JSON.generate(data)
  end

  setup do
    manifest = Rails.public_path.join('assets/.manifest.json')

    next unless manifest.exist?

    raise <<~MESSAGE
      #{manifest} exists, so Propshaft will serve the precompiled assets in
      public/assets instead of the current build in app/assets/builds. This
      test would then pass or fail based on stale output.

      Run `bundle exec rails assets:clobber` (then `yarn build && yarn build:css`)
      before running system tests.
    MESSAGE
  end
end
