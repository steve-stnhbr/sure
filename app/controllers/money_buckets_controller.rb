# The money-at-a-glance bucket breakdown, server-side once per request window
# and shared by every money-glance surface: the mobile floating pill's bottom
# sheet renders this endpoint's response into its frame, and the desktop
# surface reuses the same breakdown partial. Read-only: every figure comes from
# `Money::Bucket`, which itself owns all the money math and reads only
# `Current.family`'s own rows -- the endpoint takes no identifiers at all, so
# cross-family access is structurally impossible rather than merely filtered.
class MoneyBucketsController < ApplicationController
  def show
    # The breakdown is family + user scoped (net-cash account picks are a
    # per-user preference), invalidated whenever family account data updates,
    # and expires on its own in case the family's clock of data updates stops
    # ticking. Cached once here so both surfaces share one compute window.
    @bucket = Rails.cache.fetch(
      Current.family.build_cache_key("money_bucket/#{Current.user&.id}", invalidate_on_data_updates: true),
      expires_in: 5.minutes
    ) { Money::Bucket.for(Current.family, as_of: Date.current) }
  end
end
