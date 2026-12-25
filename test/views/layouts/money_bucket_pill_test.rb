require "test_helper"

# The money-at-a-glance mobile pill lives in the application layout: every
# family page -- the dashboard and the other mobile-relevant paths -- carries
# it, wired to the shared breakdown endpoint with the sheet filling that frame
# on tap. The intro walkthrough has its own purpose-built nav and no money yet,
# so its layout keeps the pill out.
class MoneyBucketPillViewTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
  end

  test "the dashboard wires the pill to the shared breakdown endpoint" do
    get root_path
    assert_response :ok

    assert_select "a[data-turbo-frame=sheet][href=?]", money_buckets_path do |pills|
      pill = pills.first
      assert_includes pill[:class].split, "lg:hidden", "mobile-only gating"
      assert_equal I18n.t("money_buckets.title"), pill["aria-label"]
    end

    assert_select "turbo-frame#sheet", count: 1,
      message: "the empty sheet frame the pill fills"
  end

  test "the pill rides along on every family page, not only the dashboard" do
    get transactions_path
    assert_response :ok

    assert_select "a[data-turbo-frame=sheet][href=?]", money_buckets_path
    assert_select "turbo-frame#sheet", count: 1
  end

  test "the intro walkthrough keeps the pill out of its layout" do
    sign_in users(:intro_user)
    get chats_path
    assert_response :ok

    assert_select "a[data-turbo-frame=sheet]", count: 0
  end
end
