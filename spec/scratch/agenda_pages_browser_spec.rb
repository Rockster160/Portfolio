require "rails_helper"

RSpec.describe "Agenda pages in a browser (scratch)", type: :system do
  before {
    WebMock.allow_net_connect!
    driven_by(:selenium, using: :headless_chrome, screen_size: [1200, 900])
  }
  after { WebMock.disable_net_connect!(allow_localhost: true) }

  let(:user) { create(:user, password: "password123", password_confirmation: "password123") }
  let!(:agenda) { create(:agenda, user: user, name: "Lopez") }
  let(:other) { create(:user) }
  let!(:invite) {
    theirs = create(:agenda, user: other, name: "Theirs")
    AgendaShareInvite.create!(agenda: theirs, user: user, invited_by: other)
  }

  def stayed = page.evaluate_script("window.__stay === 1")
  def screen_class = page.evaluate_script("document.querySelector('[data-agenda-screen]')?.className")

  it "moves between pages in place" do
    allow(AgendaShareInviteNotifyWorker).to receive(:perform_async)
    visit login_path
    fill_in "user[username]", with: user.username
    fill_in "user[password]", with: "password123"
    find("form input[type=submit], form button[type=submit]", match: :first).click
    sleep 1
    visit "/agenda/month"
    expect(page).to have_css("[data-agenda-app][data-agenda-screen]")
    page.execute_script("window.__stay = 1")

    find("a.agenda-page-cog", match: :first, visible: :all).execute_script("this.click()")
    expect(page).to have_css(".agendas-index-container[data-agenda-screen]")
    puts "manage: path=#{page.current_path} stay=#{stayed} calendar_in_doc=#{page.evaluate_script("!!document.querySelector('[data-agenda-app]')")} title=#{page.title}"

    find("a.agenda-card-edit").click
    expect(page).to have_css("[data-agenda-settings]")
    puts "edit: path=#{page.current_path} stay=#{stayed}"

    name = find("input[name='agenda[name]']")
    name.fill_in(with: "Lopez Family")
    page.execute_script("document.querySelector(\"input[name='agenda[name]']\").dispatchEvent(new Event('change'))")
    sleep 1
    puts "renamed: db=#{agenda.reload.name} title=#{find('[data-agenda-settings-title]').text}"

    find("a.panel-nav-row", text: "People").click
    expect(page).to have_css("[data-agenda-people] [data-people-who] input", wait: 5)
    puts "people: path=#{page.current_path} stay=#{stayed}"

    page.go_back
    expect(page).to have_css("[data-agenda-settings]")
    puts "back: path=#{page.current_path} stay=#{stayed}"
    page.go_back
    expect(page).to have_css(".agendas-index-container[data-agenda-screen]")
    puts "back2: path=#{page.current_path} stay=#{stayed} invites=#{all('.agenda-invites li').size}"

    find("button", text: "Accept").click
    sleep 1.5
    puts "accepted: path=#{page.current_path} stay=#{stayed} invites=#{all('.agenda-invites li').size} share=#{AgendaShare.where(user: user).count} screen=#{screen_class}"

    page.go_back
    sleep 1
    puts "to calendar: path=#{page.current_path} stay=#{stayed} screen=#{screen_class} pane=#{page.evaluate_script("document.querySelector('.agenda-pane:not([hidden]), .agenda-cal-page:not([hidden])')?.dataset?.view")}"
    sleep 1
    puts "picker has Theirs: #{page.evaluate_script("!!Array.from(document.querySelectorAll('.agenda-pick-menu li')).find(li => li.dataset.name === 'Theirs')")}, filter has Lopez Family: #{page.evaluate_script("document.querySelector('.agenda-filter-list[data-agenda-calendars]').textContent.includes('Lopez Family')")}"

    cached = page.evaluate_async_script(<<~JS)
      const done = arguments[0];
      (async () => {
        await navigator.serviceWorker.ready;
        await new Promise((r) => setTimeout(r, 2500));
        const names = await caches.keys();
        const out = [];
        for (const n of names) {
          const c = await caches.open(n);
          (await c.keys()).forEach((r) => { const p = new URL(r.url).pathname; if (!p.startsWith("/assets")) out.push(p); });
        }
        done(out.sort().join(","));
      })().catch((e) => done("ERR " + e.message));
    JS
    puts "cached: #{cached}"
  end
end
