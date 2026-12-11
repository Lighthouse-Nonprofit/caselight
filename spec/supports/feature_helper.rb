module FeatureHelper
  # UX rung 3: index toolbar secondary actions moved into the page-header overflow ("...")
  # dropdown. JS drivers must open it before the item is clickable; rack_test clicks hidden
  # links fine (and its click on the toggle <button type=button> is a harmless no-op).
  def click_page_header_action(label)
    if page.has_css?('.page-header__more', wait: 0)
      begin
        find('.page-header__more', match: :first).click
        settle_dropdown
      rescue StandardError
        nil
      end
    end
    click_link label
  end

  # A js driver clicks by coordinates. Bootstrap shows a dropdown menu first and Popper positions
  # it a frame later, so a click issued in between lands on the neighbouring item (Edit -> View,
  # Delete -> Edit). Call this after opening any dropdown and before clicking inside it: it waits
  # until the open menu's box has stopped moving. No-op under rack_test.
  def settle_dropdown
    return if Capybara.current_driver == :rack_test

    expect(page).to have_css('.dropdown-menu.show')
    last = nil
    40.times do
      box = page.evaluate_script(<<~JS)
        (function () {
          var m = document.querySelector('.dropdown-menu.show');
          if (!m) return null;
          var r = m.getBoundingClientRect();
          return [r.left, r.top, r.width, r.height].join(',');
        })()
      JS
      return if box && box == last

      last = box
      sleep 0.05
    end
  end

  # BS5-Q3: filling a date field focuses it and the vanillajs-datepicker panel stays open
  # over the submit button; cuprite (unlike PhantomJS) refuses to click through overlapping
  # elements. Blurring is not enough (the panel lingers) — hide any open panel outright;
  # the library re-shows it with inline styles on the next focus.
  def dismiss_datepicker
    page.execute_script(
      "document.querySelectorAll('.datepicker.active').forEach(function (el) {" \
      ' el.classList.remove("active"); el.style.display = "none"; })'
    )
  end

  # Programs index: Edit/Delete sit in the card's Actions dropdown, hidden until it is opened.
  def open_program_actions(program_stream)
    card = find('.card-header', text: program_stream.name, match: :first)
    card.find('.dropdown-toggle').click
    settle_dropdown
  end

  def progress_note_info
    expect(page).to have_content(progress_note.decorate.client)
    expect(page).to have_content(progress_note.decorate.user)
    expect(page).to have_content(progress_note.decorate.user)
    expect(page).to have_content(progress_note.decorate.progress_note_type)
    expect(page).to have_content(progress_note.decorate.location)
    expect(page).to have_content(progress_note.other_location)
    # Interventions / materials / goals are program (curriculum) fields: the show page renders
    # them on curriculum notes only (the list still shows them), so only assert them there.
    return unless progress_note.decorate.curriculum_note?

    expect(page).to have_content(progress_note.interventions.pluck(:action).join(', '))
    expect(page).to have_content(progress_note.decorate.material)
    expect(page).to have_content(progress_note.assessment_domains.pluck(:goal).join(', '))
  end
end
