require "test_helper"

# GET /money_buckets is the shared breakdown surface: every money-glance UI
# (the mobile pill's bottom sheet here, the desktop surface on its side) reads
# it. The endpoint takes no identifiers at all, so family tenancy is
# structural here: every figure is computed from Current.family by Money::Bucket
# itself, and a user can only ever ask for their own family's bucket.
class MoneyBucketsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:empty)
    @family = @user.family
  end

  test "requires a browser session even when an API key is supplied" do
    get money_buckets_path, headers: { "X-Api-Key" => api_key.display_key }
    assert_redirected_to new_session_path
  end

  test "renders the family's four buckets in Money::Bucket order" do
    sign_in @user
    @family.accounts.create!(
      name: "Checking", currency: "USD", balance: 5000,
      accountable_type: "Depository", accountable: Depository.new(subtype: "checking")
    )

    get money_buckets_path
    assert_response :ok

    labels = css_select("dl dt").map(&:text)
    assert_equal [ :available, :scheduled, :being_saved, :free_to_use ].map { |key|
      I18n.t("money_buckets.#{key}")
    }, labels

    values = css_select("dl dd").map { |dd| dd.text.strip }
    assert_equal [
      money(5000),   # available
      money(0),      # scheduled
      money(0),      # being saved
      money(5000)   # free to use
    ], values
  end

  test "can only ever show the current family's buckets" do
    sign_in @user
    @family.accounts.create!(
      name: "Checking", currency: "USD", balance: 5000,
      accountable_type: "Depository", accountable: Depository.new(subtype: "checking")
    )

    # A different family with a distinctive balance. Its figure must never
    # appear: a family can only ever ask for its own breakdown, because the
    # endpoint has nothing to parameterize on.
    other = users(:family_admin).family
    other.accounts.create!(
      name: "Other", currency: "USD", balance: 9_999_999,
      accountable_type: "Depository", accountable: Depository.new(subtype: "checking")
    )

    get money_buckets_path
    assert_response :ok

    assert_includes response.body, money(5000)
    refute_includes response.body, money(9_999_999)
  end

  test "computes the shared breakdown once, cached as the contract spells out" do
    original_cache = Rails.cache
    Rails.cache = FetchCallRecorder.new(original_cache)
    sign_in @user
    get money_buckets_path
    assert_response :ok

    key = @family.build_cache_key("money_bucket/#{@user.id}", invalidate_on_data_updates: true)
    # One fetch per request under the exact shared contract key.
    assert_equal [ [ key, { expires_in: 5.minutes } ] ],
                 Rails.cache.fetch_calls.select { |recorded_key, _|
                   recorded_key == key
                 }
  ensure
    Rails.cache = original_cache
  end

  private
    def money(amount)
      ApplicationController.helpers.format_money(Money.new(amount, "USD"), precision: 0)
    end

    def api_key
      ApiKey.create!(user: @user, name: "Bucket Read", scopes: [ "read" ],
        display_key: "money_bucket_test_#{SecureRandom.hex(8)}", source: "mobile")
    end

    # Transparent delegator that records `fetch` calls for the contract
    # assertion. The strict-stub alternative cannot tolerate every other
    # `fetch` a request triggers, and RailsSettings' settings fetch is one of
    # them.
    class FetchCallRecorder < SimpleDelegator
      attr_reader :fetch_calls

      def initialize(store)
        super(store)
        @store = store
        @fetch_calls = []
      end

      def fetch(key, options = nil, &block)
        @fetch_calls << [ key, options ]
        @store.fetch(key, options, &block)
      end
    end
end
