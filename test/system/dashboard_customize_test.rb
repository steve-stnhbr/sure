require "application_system_test_case"

class DashboardCustomizeTest < ApplicationSystemTestCase
  setup do
    @user = users(:family_admin)
  end

  test "hides a widget from the keyboard and adds it back" do
    sign_in @user
    net_worth = I18n.t("pages.dashboard.net_worth_chart.title")

    click_on I18n.t("pages.dashboard.customize.start"), match: :first
    find_button(I18n.t("pages.dashboard.customize.hide", title: net_worth)).send_keys(:enter)

    assert_no_selector "section[data-section-key='net_worth_chart']"
    assert_equal net_worth, page.evaluate_script("document.activeElement.textContent").strip

    click_on net_worth
    assert_selector "section[data-section-key='net_worth_chart']"
    assert_equal "net_worth_chart", page.evaluate_script("document.activeElement.dataset.sectionKey")

    click_on I18n.t("pages.dashboard.customize.done")
    assert_no_button I18n.t("pages.dashboard.customize.hide", title: net_worth)
  end

  test "a widget moved with the keyboard keeps its new place" do
    sign_in @user
    first, second = all("section[data-section-key]").first(2).map { |section| section["data-section-key"] }
    record_saved_section_order

    find("section[data-section-key='#{first}']").send_keys(:enter)
    page.send_keys(:arrow_down)
    page.send_keys(:enter)

    assert_selector "html[data-order-saved='200']"
    saved_order = @user.reload.dashboard_section_order
    assert_operator saved_order.index(second), :<, saved_order.index(first)
  end

  test "a widget dropped on the lower half of the last widget moves to the end" do
    sign_in @user
    keys = all("section[data-section-key]").map { |section| section["data-section-key"] }
    record_saved_section_order

    page.execute_script(<<~JS, keys.first, keys.last)
      const [draggedKey, targetKey] = arguments;
      const dragged = document.querySelector(`section[data-section-key='${draggedKey}']`);
      const target = document.querySelector(`section[data-section-key='${targetKey}']`);
      const box = target.getBoundingClientRect();
      const point = { clientX: box.left + box.width / 2, clientY: box.bottom - 5 };
      const dataTransfer = new DataTransfer();
      dragged.dispatchEvent(new DragEvent("dragstart", { bubbles: true, dataTransfer }));
      target.dispatchEvent(new DragEvent("dragover", { bubbles: true, cancelable: true, dataTransfer, ...point }));
      target.dispatchEvent(new DragEvent("drop", { bubbles: true, cancelable: true, dataTransfer, ...point }));
      dragged.dispatchEvent(new DragEvent("dragend", { bubbles: true, dataTransfer }));
    JS

    assert_selector "html[data-order-saved='200']"
    assert_equal keys.drop(1) + [ keys.first ], @user.reload.dashboard_section_order.select { |key| keys.include?(key) }
  end

  test "a drop that did not start on a widget changes nothing" do
    sign_in @user
    keys = all("section[data-section-key]").map { |section| section["data-section-key"] }
    record_saved_section_order

    # One finished widget drag, then a file or text dragged in from outside.
    page.execute_script(<<~JS, keys.first, keys.last)
      const [draggedKey, targetKey] = arguments;
      const dragged = document.querySelector(`section[data-section-key='${draggedKey}']`);
      const target = document.querySelector(`section[data-section-key='${targetKey}']`);
      const box = target.getBoundingClientRect();
      const point = { clientX: box.left + box.width / 2, clientY: box.top + 5 };
      const drag = (element, type, init = {}) =>
        element.dispatchEvent(new DragEvent(type, { bubbles: true, cancelable: true, dataTransfer: new DataTransfer(), ...init }));
      drag(dragged, "dragstart");
      drag(dragged, "dragend");
      drag(target, "dragover", point);
      drag(target, "drop", point);
    JS

    assert_equal keys, all("section[data-section-key]").map { |section| section["data-section-key"] }
    assert_no_text "null"
    assert_nil page.evaluate_script("document.documentElement.dataset.orderRequests")
  end

  test "customize mode maps widget sizes and saved coordinates onto the grid" do
    sign_in @user
    @user.update_dashboard_preferences({
      "dashboard_two_column" => true,
      "dashboard_section_layout" => {
        "spending_trend" => { "x" => 6, "y" => 4, "w" => 6, "h" => 7 },
        "net_worth_chart" => { "col_span" => "full" }
      }
    })
    # Below the desktop threshold (1210px) the grid never initializes, so the
    # server-rendered mapping is the whole story; above it GridStack repacks
    # and rewrites the attributes it is reading here.
    page.current_window.resize_to(1100, 1000)

    visit root_path(customize: true)

    trend = find("[gs-id='spending_trend']")
    assert_equal "6", trend["gs-x"]
    assert_equal "4", trend["gs-y"]
    assert_equal "6", trend["gs-w"]
    assert_equal "7", trend["gs-h"]
    assert_equal "6", trend["gs-min-w"]
    assert_equal "12", trend["gs-max-w"]

    # Charts keep the width their @md container tier needs (half the grid);
    # other widgets may go as narrow as three columns.
    assert_equal "6", find("[gs-id='net_worth_chart']")["gs-min-w"]
    assert_equal "12", find("[gs-id='net_worth_chart']")["gs-w"]
    assert_equal "3", find("[gs-id='outflows_donut']")["gs-min-w"]

    # The Sankey carries a height floor (min_height 384px -> 5 rows).
    assert_equal "5", find("[gs-id='cashflow_sankey']")["gs-min-h"]
  end

  test "customize mode offers four widths and saves the choice in columns" do
    sign_in @user
    @user.update_dashboard_preferences({
      "dashboard_two_column" => true,
      "dashboard_section_layout" => {
        # Two thirds, saved as a column count; full, in the legacy wording.
        "balance_sheet" => { "col_span" => 8 },
        "investment_summary" => { "col_span" => "full" }
      }
    })
    page.current_window.resize_to(1100, 1000)

    visit root_path(customize: true)

    assert_equal "8", find("[gs-id='balance_sheet']")["gs-w"]
    assert_equal "12", find("[gs-id='investment_summary']")["gs-w"]

    # The menu offers four widths and marks the saved one: two thirds for the
    # balance sheet, full for the investment summary.
    %w[balance_sheet investment_summary].each do |key|
      assert_equal %w[4 6 8 12], all("section[data-section-key='#{key}'] button[data-columns]", visible: :all).map { |button| button["data-columns"] }
    end
    assert_selector "section[data-section-key='balance_sheet'] .segmented-control__segment--active[data-columns='8']", count: 1, visible: :all
    assert_selector "section[data-section-key='investment_summary'] .segmented-control__segment--active[data-columns='12']", count: 1, visible: :all
  end

  test "a grid layout change saves the widget coordinates" do
    sign_in @user
    @user.update_dashboard_preferences({ "dashboard_two_column" => true })

    visit root_path(customize: true)
    page.current_window.resize_to(1600, 1000)
    page.document.synchronize do
      assert page.evaluate_script(<<~JS)
        (() => {
          const grid = document.querySelector("[data-controller~='dashboard-gridstack']");
          return !!grid && !!grid.gridstack;
        })()
      JS
    end

    saved_client_layout = page.evaluate_script(<<~JS)
      (() => {
        const container = document.querySelector("[data-controller~='dashboard-gridstack']");
        const controller = window.Stimulus.getControllerForElementAndIdentifier(container, "dashboard-gridstack");
        const item = container.querySelector("[gs-id='outflows_donut']");
        // A drag-style layout change; GridStack may repack y when the cell
        // collides with another widget. The client saves whatever it lands on.
        container.gridstack.update(item, { x: 3, y: 2, w: 9, h: 2 });
        controller.saveNow();
        const node = item.gridstackNode;
        return { x: node.x, y: node.y, w: node.w, h: node.h };
      })()
    JS

    # The requested width and height survive the packing step.
    assert_equal 9, saved_client_layout["w"]
    assert_equal 2, saved_client_layout["h"]

    wait_until(timeout: 10) do
      @user.reload.preferences.dig("dashboard_section_layout", "outflows_donut") == saved_client_layout
    end
  end

  test "alt arrows resize the focused card and keep the layout" do
    sign_in @user
    @user.update_dashboard_preferences({ "dashboard_two_column" => true })

    visit root_path(customize: true)
    page.current_window.resize_to(1600, 1000)
    page.document.synchronize do
      assert page.evaluate_script(<<~JS)
        (() => {
          const grid = document.querySelector("[data-controller~='dashboard-gridstack']");
          return !!grid && !!grid.gridstack;
        })()
      JS
    end

    item = find("[gs-id='outflows_donut']")
    section = find("section[data-section-key='outflows_donut']")
    before = item["gs-h"].to_i

    section.click
    section.send_keys([ :alt, :arrow_down ])

    page.document.synchronize do
      assert_equal (before + 1), item["gs-h"].to_i
    end

    page.evaluate_script(<<~JS)
      (() => {
        const container = document.querySelector("[data-controller~='dashboard-gridstack']");
        const controller = window.Stimulus.getControllerForElementAndIdentifier(container, "dashboard-gridstack");
        return controller.saveNow();
      })()
    JS

    wait_until(timeout: 10) { @user.reload.preferences.dig("dashboard_section_layout", "outflows_donut", "h") == before + 1 }
    assert_equal (before + 1), @user.reload.preferences.dig("dashboard_section_layout", "outflows_donut", "h")
  end
end
