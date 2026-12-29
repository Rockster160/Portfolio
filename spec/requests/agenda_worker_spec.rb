require "rails_helper"

# The Agenda's service worker, as the server draws it, run in node.
RSpec.describe "Agenda service worker" do
  let(:result) {
    get "/agenda_sw.js"

    JsRunner.eval_module(
      <<~JS,
        import { FakeCacheStorage, fakeNetwork, loadWorker, request } from #{sandbox.to_json};
        const caches = new FakeCacheStorage();
        const network = fakeNetwork({ "/agenda/sync/bootstrap": "first" });
        const worker = loadWorker("agenda_sw.js", { caches, network, text: #{response.body.to_json} });
        const sync = async () => {
          const { status, body } = await worker.load(request("/agenda/sync/bootstrap", { json: true }));
          return { status, body };
        };
        const online = await sync();
        const kept = [];
        for (const name of await caches.keys()) kept.push(...(await caches.open(name)).paths());
        network.mode = "offline";
        const offline = await sync();

        const waits = [];
        worker.listeners.push({
          data: { json: () => ({ title: "Standup in 5", body: "Office", data: { count: 2 } }) },
          waitUntil: (work) => waits.push(work),
        });
        await Promise.all(waits);
        console.log(JSON.stringify({ online, kept, offline, push: worker.acted, taps: !!worker.listeners.notificationclick }));
      JS
      symbolize: true,
    )
  }
  let(:sandbox) { Rails.root.join("spec/javascript/worker_sandbox.js").to_s }

  # The page keeps its own copy of the calendar with the changes made since on it, so an old answer
  # handed back as if it were new would undo them.
  it "never keeps a sync answer, or gives an old one back with no connection", :aggregate_failures do
    expect(result[:online]).to eq({ status: 200, body: "first" })
    expect(result[:kept]).to be_empty
    expect(result[:offline]).to eq({ status: 503, body: { offline: true }.to_json })
  end

  it "shows notifications, and opens the calendar from one" do
    expect(result[:push]).to include(badgeSet: 2, notified: { title: "Standup in 5", body: "Office" })
    expect(result[:taps]).to be(true)
  end

  # A scope holds one worker, so turning notifications on with another took the pages' away.
  it "is the only worker the notifications sign up with" do
    names = JsRunner.eval_module(
      <<~JS,
        const names = [];
        Object.defineProperty(globalThis, "navigator", { configurable: true, value: { serviceWorker: {
          register:        async (name) => { names.push(name); return {}; },
          getRegistration: async () => null,
        } } });
        globalThis.window = {};
        globalThis.document = { addEventListener() {}, querySelector: () => null };
        const push = await import(#{Rails.root.join("app/javascript/src/agenda/agenda_push.js").to_s.to_json});
        await push.ensureAgendaServiceWorker();
        console.log(JSON.stringify(names));
      JS
      symbolize: true,
    )

    expect(names).to eq(["/agenda_sw.js"])
  end
end
