# frozen_string_literal: true

module MoneyBucketsHelper
  BUCKET_ICONS = {
    available: "wallet",
    scheduled: "calendar-clock",
    being_saved: "piggy-bank",
    free_to_use: "hand-coins"
  }.freeze

  # The strip's one visual atom: the three drawn segments of its bar. The
  # colors read as what the money is for, not which bucket it came from --
  # scheduled is owed money in the app's pending tone, being_saved is earmarked
  # for goals, and free_to_use, the family's own free money, carries the
  # most prominent color.
  SEGMENT_CLASSES = {
    scheduled: "bg-warning",
    being_saved: "bg-info",
    free_to_use: "bg-success"
  }.freeze

  # The strip is at a glance: one thicker bar (h-5 instead of the old
  # h-2 rule) carries each segment's amount as a small tabular figure inside
  # it. Below this share a segment is a sliver too narrow to hold a
  # formatted amount: a smaller share only crowds the figure, so the
  # segment stays color-only and the strip's tooltip, the popover and the
  # mobile sheet carry the exact amount.
  SEGMENT_LABEL_MIN_SHARE = 15.0

  # In-bar figures need AA contrast on every fill in BOTH themes, per the
  # fill/label contrast note in DS::Pill: the warning fill is a yellow in light
  # and dark, where black clears it both ways, while the blue and green fills
  # carry white in light but their dark-theme lightened tones demand black.
  SEGMENT_LABEL_CLASSES = {
    scheduled: "text-black",
    being_saved: "text-white theme-dark:text-black",
    free_to_use: "text-white theme-dark:text-black"
  }.freeze

  # The four money-at-a-glance buckets for the signed in family, computed at
  # most once per five minutes per user -- exactly the caching Money::Bucket's
  # header prescribes. The key is user-scoped because the available bucket
  # follows the current user's chosen net-cash accounts, and it invalidates
  # whenever the family's account data updates. The sidebar strip and the
  # popover (`GET /money_buckets`) read this one (cached) bucket, so the two
  # surfaces can never disagree.
  def cached_money_bucket
    # When a controller action already assigned the bucket for this request
    # (MoneyBucketsController#show does), every later layout-rendered strip
    # read reuses it, so one request computes and fetches at most once.
    return @bucket if defined?(@bucket) && !@bucket.nil?

    Rails.cache.fetch(
      Current.family.build_cache_key("money_bucket/#{Current.user&.id}", invalidate_on_data_updates: true),
      expires_in: 5.minutes
    ) { Money::Bucket.for(Current.family) }
  end

  # The application-layout strip uses this read-only variant instead: it
  # renders the family's bucket when a five-minute entry already exists
  # (written by the popover's or the mobile sheet's GET /money_buckets), but it
  # never runs the bucket computation itself. A family's first visit sees the
  # strip's neutral track until the popover or the sheet is opened once, so
  # the layout adds no bucket queries to any page the guards measure.
  def read_money_bucket
    return @bucket if defined?(@bucket) && !@bucket.nil?

    Rails.cache.read(
      Current.family.build_cache_key("money_bucket/#{Current.user&.id}", invalidate_on_data_updates: true)
    )
  end

  # Percent widths for the strip's bar segments. `available` is the bar's
  # total width, and a bucket never goes below zero, so the three drawn
  # segments -- scheduled, being_saved and the free_to_use remainder -- fill
  # exactly 100% in the usual case. When scheduled plus being_saved overdraw
  # the family's available money, free_to_use is already clamped to zero by the
  # PORO and the two owed segments share the whole bar instead of overflowing
  # it, so the mapping never exceeds 100%, with no zero-width sliver for a
  # zero bucket.
  def money_bucket_segment_shares(bucket)
    shares = SEGMENT_CLASSES.keys.index_with do |key|
      bucket.public_send(key).amount.to_f
    end
    denominator = shares.values.sum

    return {} unless denominator.positive?

    shares.transform_values { |value| value / denominator * 100 }
  end

  # Whether a segment is wide enough to carry its amount as an in-bar label:
  # `SEGMENT_LABEL_MIN_SHARE` of the strip. Narrower segments stay color-only
  # slivers whose figures live with the strip's tooltip, the popover and the
  # mobile sheet instead of being smashed into the bar.
  def money_bucket_segment_labeled?(share)
    share >= SEGMENT_LABEL_MIN_SHARE
  end

  # The strip's in-bar labels carry the wide segments' amounts now, but the
  # slivers and the fine detail still reach for the tooltip: hover users and
  # assistive tech get the five labeled amounts (available included, which
  # splits off no segment) from the strip's own title text. until_income
  # additionally carries its income date, so its figure reads as a horizon
  # ("... until the 3rd") rather than a nameless sum.
  def money_bucket_strip_text(bucket)
    Money::Bucket::KEYS.map do |key|
      line = "#{t("money_buckets.#{key}")}: #{format_money(bucket.public_send(key), precision: 0)}"
      line += " (#{I18n.l(bucket.next_income_on, format: :short)})" if key == :until_income && bucket.next_income_on
      line
    end.join(" · ")
  end
end
