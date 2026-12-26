require "test_helper"

# The strip's segment math: what share of the bar each drawn bucket takes, and
# which segments are wide enough to carry their amount as an in-bar label. The
# bucket amounts themselves stay in `Money::Bucket`'s hands; this module only
# decides how the bar hands out the width, and how much fits in it.
class MoneyBucketsHelperTest < ActionView::TestCase
  # format_money lives in ApplicationHelper, not MoneyBucketsHelper.
  include ApplicationHelper

  test "shares the bar over the family's available money" do
    bucket = bucket(available: 1000, scheduled: 200, being_saved: 100, free_to_use: 700)

    assert_equal({ scheduled: 20.0, being_saved: 10.0, free_to_use: 70.0 },
                 money_bucket_segment_shares(bucket))
  end

  test "an overdrawn family scales the owed segments instead of overflowing the bar" do
    bucket = bucket(available: 100, scheduled: 60, being_saved: 70, free_to_use: 0)
    shares = money_bucket_segment_shares(bucket)

    assert_in_delta 46.153_846, shares[:scheduled], 0.000_001
    assert_in_delta 53.846_153, shares[:being_saved], 0.000_001
    assert_equal 0.0, shares[:free_to_use], "free_to_use stays a zero share, never a sliver"
    assert_in_delta 100, shares.values.sum, 0.000_001
  end

  test "a family with no buckets shares none" do
    bucket = bucket(available: 0, scheduled: 0, being_saved: 0, free_to_use: 0)

    assert_empty money_bucket_segment_shares(bucket)
  end

  test "only segments wide enough to hold a figure carry an in-bar label" do
    # `SEGMENT_LABEL_MIN_SHARE` is the cutoff: at or above it the strip prints
    # the bucket's amount inside the segment, below it the segment stays a
    # color-only sliver that the tooltip and the popover carry instead.
    assert money_bucket_segment_labeled?(MoneyBucketsHelper::SEGMENT_LABEL_MIN_SHARE),
           "a share at the threshold is labeled"
    assert money_bucket_segment_labeled?(30.0), "a clearly wide segment is labeled"
    refute money_bucket_segment_labeled?(MoneyBucketsHelper::SEGMENT_LABEL_MIN_SHARE - 0.01),
           "anything narrower than the threshold stays color-only"
  end

  test "the strip's tooltip text carries the five labeled amounts" do
    income_day = Date.current.next_month.beginning_of_month
    bucket = bucket(available: 1000, until_income: 350, next_income_on: income_day,
                     scheduled: 200, being_saved: 100, free_to_use: 700)
    text = money_bucket_strip_text(bucket)
    parts = text.split(" · ")

    Money::Bucket::KEYS.each_with_index do |key, index|
      assert_includes parts[index], I18n.t("money_buckets.#{key}"),
                      "each bucket reads as label + amount"
      assert_includes parts[index], format_money(bucket.public_send(key), precision: 0),
                      "#{key}'s amount is carried in the tooltip"
    end

    # until_income is the one figure that needs its horizon to read as "this
    # far": the income date travels with the amount.
    until_income_row = parts[Money::Bucket::KEYS.index(:until_income)]
    assert_includes until_income_row, I18n.l(income_day, format: :short)
  end

  test "a family without a planned income shows the amount without a date" do
    bucket = bucket(available: 1000, scheduled: 200, being_saved: 100, free_to_use: 700)
    text = money_bucket_strip_text(bucket)
    without_date = text.split(" · ")[Money::Bucket::KEYS.index(:until_income)]

    assert_includes without_date, format_money(Money.new(0, "USD"), precision: 0),
                    "no upcoming income means nothing owed before one"
    refute_includes without_date, "(", "no date is invented without a planned income"
  end

  private
    # The helper only reads four amounts and their one horizon off its bucket,
    # so for the share math anything exposing those reads is a faithful stand-in.
    def bucket(available:, until_income: 0, next_income_on: nil, scheduled:, being_saved:, free_to_use:)
      OpenStruct.new(
        available: Money.new(available, "USD"),
        until_income: Money.new(until_income, "USD"),
        next_income_on: next_income_on,
        scheduled: Money.new(scheduled, "USD"),
        being_saved: Money.new(being_saved, "USD"),
        free_to_use: Money.new(free_to_use, "USD")
      )
    end
end
