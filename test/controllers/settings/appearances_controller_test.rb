require "test_helper"

class Settings::AppearancesControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
  end

  test "group by date toggle is hidden when compact table is disabled" do
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true, "transactions_compact" => false))

    get settings_appearance_url

    assert_response :success
    assert_no_selector_for_group_by_date
  end

  test "group by date toggle is shown when compact table is enabled" do
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true, "transactions_compact" => true))

    get settings_appearance_url

    assert_response :success
    assert_select "input#user_transactions_group_by_date"
  end

  test "group by date toggle is hidden when preview features are disabled entirely" do
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => false, "transactions_compact" => true))

    get settings_appearance_url

    assert_response :success
    assert_no_selector_for_group_by_date
  end

  test "show notes toggle is shown when compact table is enabled" do
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true, "transactions_compact" => true))

    get settings_appearance_url

    assert_response :success
    assert_select "input#user_transactions_show_notes"
  end

  test "show notes toggle is shown without the compact table and preview features" do
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => false, "transactions_compact" => false))

    get settings_appearance_url

    assert_response :success
    assert_select "input#user_transactions_show_notes"
  end

  test "show notes switch is named and described by its row" do
    get settings_appearance_url

    assert_response :success
    switch = css_select("input#user_transactions_show_notes").first
    assert_select "p##{switch["aria-labelledby"]}", text: I18n.t("settings.appearances.show.show_notes_title")
    assert_select "p##{switch["aria-describedby"]}", text: I18n.t("settings.appearances.show.show_notes_description")
  end

  test "show notes toggle is off by default" do
    get settings_appearance_url

    assert_response :success
    assert_select "input#user_transactions_show_notes:not([checked])"
  end

  test "updating show notes persists the preference" do
    patch settings_appearance_url, params: { user: { transactions_show_notes: "1" } }

    assert_redirected_to settings_appearance_url
    assert @user.reload.transactions_show_notes?
  end

  test "admin can enable auto-generate transaction names for the whole family" do
    sign_in users(:family_admin)
    families(:dylan_family).update!(auto_generate_transaction_names: false)

    patch settings_appearance_path, params: { family: { auto_generate_transaction_names: "1" } }

    assert_redirected_to settings_appearance_path
    assert families(:dylan_family).reload.auto_generate_transaction_names?
  end

  test "admin can disable auto-generate transaction names for the whole family" do
    sign_in users(:family_admin)
    families(:dylan_family).update!(auto_generate_transaction_names: true)

    patch settings_appearance_path, params: { family: { auto_generate_transaction_names: "0" } }

    assert_redirected_to settings_appearance_path
    assert_not families(:dylan_family).reload.auto_generate_transaction_names?
  end

  test "non-admin family member cannot change the family-wide setting" do
    sign_in users(:family_member)
    families(:dylan_family).update!(auto_generate_transaction_names: false)

    patch settings_appearance_path, params: { family: { auto_generate_transaction_names: "1" } }

    assert_redirected_to settings_appearance_path
    assert_not families(:dylan_family).reload.auto_generate_transaction_names?
  end

  test "the dashboard card list carries an on switch for every card, with the feed preview-only" do
    get settings_appearance_url

    assert_response :success
    cards = PagesController::DASHBOARD_SECTION_LAYOUTS.keys - %w[insights_feed]
    cards.each do |key|
      assert_select "input#user_dashboard_cards_#{key}[checked]"
    end
    assert_select "input#user_dashboard_cards_insights_feed", count: 0
  end

  test "the settings page lists the insights feed card only with preview features" do
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))

    get settings_appearance_url

    assert_response :success
    assert_select "input#user_dashboard_cards_insights_feed[checked]"
  end

  test "the settings page marks a card the user already hid as off, and its switch is named by its row" do
    @user.update_dashboard_section_hidden("recent_transactions", true)

    get settings_appearance_url

    assert_response :success
    assert_select "input#user_dashboard_cards_recent_transactions:not([checked])"
    assert_select "input#user_dashboard_cards_net_worth_chart[checked]"

    switch = css_select("input#user_dashboard_cards_recent_transactions").first
    assert_select "p##{switch["aria-labelledby"]}", text: I18n.t("pages.dashboard.recent_transactions.title")
  end

  test "turning a dashboard card switch off hides it, and only that card" do
    patch settings_appearance_url, params: { user: { dashboard_cards: { recent_transactions: "0" } } }

    assert_redirected_to settings_appearance_url
    assert_equal %w[recent_transactions], @user.reload.dashboard_hidden_sections

    get root_path
    assert_select "[data-testid='recent-transactions-section']", count: 0
    assert_select "[data-testid='net-worth-chart-section']", 1
  end

  test "turning a dashboard card switch back on returns it to the dashboard" do
    @user.update_dashboard_section_hidden("recent_transactions", true)

    patch settings_appearance_url, params: { user: { dashboard_cards: { recent_transactions: "1" } } }

    assert_redirected_to settings_appearance_url
    assert_equal [], @user.reload.dashboard_hidden_sections
  end

  test "a dashboard card switch does not clobber another card's hidden state" do
    @user.update_dashboard_section_hidden("net_worth_chart", true)

    patch settings_appearance_url, params: { user: { dashboard_cards: { recent_transactions: "0" } } }

    assert_equal %w[net_worth_chart recent_transactions], @user.reload.dashboard_hidden_sections
  end

  test "an unknown dashboard card key is ignored" do
    patch settings_appearance_url, params: { user: { dashboard_cards: { made_up_card: "0" } } }

    assert_redirected_to settings_appearance_path
    assert_equal [], @user.reload.dashboard_hidden_sections
  end
  private
    def assert_no_selector_for_group_by_date
      assert_select "input#user_transactions_group_by_date", count: 0
    end
end
