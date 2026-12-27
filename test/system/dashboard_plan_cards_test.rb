require "application_system_test_case"

# The three plan summary cards: the family's savings goals, the current
# month's budget remainder and the transactions still to review. Each is
# family- or user-bound data in card form: a card renders when its source of
# truth exists and stays out of the way otherwise, so the assertions are
# presence and absence, with the number math owned by the models' own suites.
class DashboardPlanCardsTest < ApplicationSystemTestCase
  setup do
    @user = users(:family_admin)
    @family = @user.family
  end

  test "shows the active savings goals once the preview flag is on" do
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))

    sign_in @user
    visit root_path

    assert_selector "[data-testid='goals-progress-section']"
    within "[data-testid='goals-progress-section']" do
      assert_text "Vacation in Italy"
      assert_link I18n.t("pages.dashboard.goals_progress.see_all")
    end
  end

  test "stays out of the way without goals, a set-up budget or transactions to review" do
    clear_plan_cards_data

    sign_in @user
    visit root_path

    # Goals live behind the preview flag, which is off for this user, so the
    # goals card is not offered at all rather than shown linking to a page
    # this reader cannot reach.
    assert_no_selector "[data-testid='goals-progress-section']"
    assert_no_selector "[data-testid='budget-status-section']"
    assert_no_selector "[data-testid='review-inbox-section']"
  end

  test "shows the free-to-spend remainder of the current budget" do
    sign_in @user
    visit root_path

    assert_selector "[data-testid='budget-status-section']"
    within "[data-testid='budget-status-section']" do
      # The fixture budget has 5000 budgeted against 10 spent (Starbucks).
      assert_text "$4,990.00"
      assert_link I18n.t("pages.dashboard.budget_status.see_all")
    end
  end

  test "shows the transactions still waiting for a category" do
    fresh = create_uncategorized_transaction(name: "Uncategorized market", amount: 42.5, date: Date.current)

    sign_in @user
    visit root_path

    assert_selector "[data-testid='review-inbox-section']"
    within "[data-testid='review-inbox-section']" do
      assert_text "Uncategorized market"
      assert_link I18n.t("pages.dashboard.review_inbox.review_all")
    end
  end

  private
    # The fixture family ships with a current budget and two uncategorized
    # transfer entries; the absence test needs none of the three cards' data.
    def clear_plan_cards_data
      @family.budgets.destroy_all
      @family.transactions.where(category_id: nil).update_all(category_id: categories(:one).id)
    end

    def create_uncategorized_transaction(name:, amount:, date:)
      accounts(:depository).entries.create!(
        name: name, date: date, currency: "USD", amount: amount,
        entryable: Transaction.new
      )
    end
end
