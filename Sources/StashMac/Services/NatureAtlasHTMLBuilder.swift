import Foundation

/// Builds a self-contained, interactive Biogeographic & Seasonality Atlas HTML
/// document from one or more stashed `NatureData` specimens.
///
/// Inspired by botanical/mycological dark-forest field guides:
/// - **Interactive Map & Regions:** 50-state Albers USA D3/TopoJSON map (with
///   offline tile-grid fallback), non-US/macro-region pills, user GPS observation
///   pins, Biogeographic vs Live Seasonality Heatmap modes, and a 12-month
///   animated scrubber with Play/Pause.
/// - **Species Directory:** Filterable grid of all stashed nature specimens.
/// - **ID & Look-Alike Safety:** Dynamic local SVG morphological diagram,
///   prioritized look-alike danger cards, and diagnostic comparison table.
enum NatureAtlasHTMLBuilder {

    enum InitialTab: String {
        case atlas
        case species
        case safety
    }

    struct SpecimenPayload: Encodable {
        let id: String
        let title: String
        let notes: String
        let lat: Double?
        let lon: Double?
        let capturedAt: String?
        let nature: NatureData
    }

    static func buildHTML(
        focusedItem: StashItem,
        allItems: [StashItem],
        initialTab: InitialTab = .atlas
    ) -> String {
        var specimens: [SpecimenPayload] = []
        var seenIDs: Set<String> = []

        func appendItem(_ item: StashItem) {
            guard !seenIDs.contains(item.id), let nat = item.nature else { return }
            seenIDs.insert(item.id)
            specimens.append(
                SpecimenPayload(
                    id: item.id,
                    title: item.title,
                    notes: item.notes ?? "",
                    lat: item.location?.lat,
                    lon: item.location?.lon,
                    capturedAt: (item.capturedAt ?? item.createdAt).ISO8601Format(),
                    nature: nat
                )
            )
        }

        appendItem(focusedItem)
        for item in allItems {
            appendItem(item)
        }

        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let jsonData = (try? encoder.encode(specimens)) ?? Data("[]".utf8)
        let rawJSON = String(data: jsonData, encoding: .utf8) ?? "[]"
        // Escape </script> sequences so embedded JSON is always safe inside <script>.
        let safeJSON = rawJSON.replacingOccurrences(of: "</", with: "<\\/")

        let focusedIDJSON = (try? String(data: encoder.encode(focusedItem.id), encoding: .utf8)) ?? "\"\""
        let initialTabJSON = (try? String(data: encoder.encode(initialTab.rawValue), encoding: .utf8)) ?? "\"atlas\""
        let pageTitle = escapeHTML(focusedItem.nature?.commonName ?? focusedItem.title)

        return htmlTemplate
            .replacingOccurrences(of: "__PAGE_TITLE__", with: pageTitle)
            .replacingOccurrences(of: "__SPECIMENS_JSON__", with: safeJSON)
            .replacingOccurrences(of: "__FOCUSED_ID__", with: focusedIDJSON)
            .replacingOccurrences(of: "__INITIAL_TAB__", with: initialTabJSON)
    }

    private static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static let htmlTemplate: String = #"""
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>__PAGE_TITLE__ — Stash Biogeographic &amp; Seasonality Atlas</title>
  <script src="https://d3js.org/d3.v7.min.js"></script>
  <script src="https://unpkg.com/topojson-client@3"></script>
  <style>
    :root {
      --forest-950: #0b120e;
      --forest-900: #111c16;
      --forest-850: #16241c;
      --forest-800: #1c2e24;
      --forest-700: #284133;
      --forest-600: #385a47;
      --amber-50: #fffbeb;
      --amber-200: #fde68a;
      --amber-300: #fcd34d;
      --amber-400: #fbbf24;
      --amber-500: #f59e0b;
      --amber-600: #d97706;
      --rose-300: #fda4af;
      --rose-400: #fb7185;
      --rose-500: #f43f5e;
      --emerald-200: #a7f3d0;
      --emerald-300: #6ee7b7;
      --emerald-400: #34d399;
      --text-main: #f1f5f2;
      --text-muted: rgba(167, 243, 208, 0.72);
      --text-dim: rgba(167, 243, 208, 0.48);
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      background-color: var(--forest-950);
      background-image: radial-gradient(rgba(251, 191, 36, 0.06) 1px, transparent 1px);
      background-size: 24px 24px;
      color: var(--text-main);
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", system-ui, sans-serif;
      -webkit-font-smoothing: antialiased;
      min-height: 100vh;
      display: flex;
      flex-direction: column;
    }
    h1, h2, h3, .serif {
      font-family: "New York", "Iowan Old Style", Georgia, serif;
      margin: 0;
    }
    .mono { font-family: "SF Mono", "JetBrains Mono", ui-monospace, monospace; }
    ::-webkit-scrollbar { width: 6px; height: 6px; }
    ::-webkit-scrollbar-track { background: var(--forest-900); }
    ::-webkit-scrollbar-thumb { background: var(--forest-700); border-radius: 999px; }
    ::-webkit-scrollbar-thumb:hover { background: var(--amber-500); }

    header {
      position: sticky; top: 0; z-index: 30;
      background: rgba(11, 18, 14, 0.92);
      backdrop-filter: blur(12px);
      border-bottom: 1px solid var(--forest-800);
      padding: 12px 20px;
    }
    .header-inner {
      max-width: 1480px; margin: 0 auto;
      display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 12px;
    }
    .brand { display: flex; align-items: center; gap: 12px; }
    .emblem {
      width: 38px; height: 38px; border-radius: 10px;
      background: linear-gradient(135deg, rgba(251,191,36,0.22), rgba(217,119,6,0.1));
      border: 1px solid rgba(251,191,36,0.4);
      display: flex; align-items: center; justify-content: center; color: var(--amber-400);
      flex-shrink: 0;
    }
    .brand h1 { font-size: 18px; color: var(--amber-50); letter-spacing: -0.01em; }
    .brand-sub { font-size: 11px; color: var(--text-muted); margin-top: 2px; }
    .badge {
      display: inline-flex; align-items: center; gap: 4px;
      padding: 2px 8px; border-radius: 999px; font-size: 10px; font-weight: 600;
      text-transform: uppercase; letter-spacing: 0.04em;
    }
    .badge-amber { background: rgba(245,158,11,0.16); color: var(--amber-300); border: 1px solid rgba(245,158,11,0.35); }
    .badge-emerald { background: rgba(16,185,129,0.18); color: var(--emerald-300); border: 1px solid rgba(16,185,129,0.38); }
    .badge-rose { background: rgba(244,63,94,0.2); color: var(--rose-300); border: 1px solid rgba(244,63,94,0.42); }
    .badge-muted { background: var(--forest-800); color: var(--text-muted); border: 1px solid var(--forest-700); }

    nav.tabs {
      display: flex; gap: 4px; padding: 4px;
      background: var(--forest-900); border: 1px solid var(--forest-800); border-radius: 12px;
    }
    nav.tabs button {
      border: none; background: transparent; color: var(--text-muted);
      padding: 7px 14px; border-radius: 8px; font-size: 12px; font-weight: 600;
      cursor: pointer; transition: all 0.15s ease;
    }
    nav.tabs button:hover { color: #fff; background: var(--forest-800); }
    nav.tabs button.active { background: var(--amber-500); color: var(--forest-950); }

    main {
      flex: 1; max-width: 1480px; width: 100%; margin: 0 auto; padding: 18px 20px 28px;
    }
    .hidden { display: none !important; }

    .atlas-grid {
      display: grid; grid-template-columns: minmax(0, 8fr) minmax(300px, 4fr); gap: 18px;
      align-items: start;
    }
    @media (max-width: 980px) { .atlas-grid { grid-template-columns: 1fr; } }

    .card {
      background: rgba(17, 28, 22, 0.94);
      border: 1px solid var(--forest-800);
      border-radius: 16px;
      padding: 16px;
      box-shadow: 0 12px 30px rgba(0,0,0,0.35);
    }
    .stack { display: flex; flex-direction: column; gap: 14px; }

    .controls-bar {
      display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 12px;
    }
    .control-label {
      font-size: 10px; text-transform: uppercase; letter-spacing: 0.08em; color: var(--text-dim); margin-bottom: 5px;
    }
    .segmented {
      display: inline-flex; background: var(--forest-950); border: 1px solid var(--forest-800);
      border-radius: 10px; padding: 3px; gap: 3px;
    }
    .segmented button {
      border: none; background: transparent; color: var(--text-muted);
      padding: 6px 12px; border-radius: 7px; font-size: 12px; font-weight: 600; cursor: pointer;
    }
    .segmented button.active { background: var(--amber-500); color: var(--forest-950); }
    select.species-select {
      background: var(--forest-950); border: 1px solid var(--forest-700); color: var(--amber-50);
      border-radius: 10px; padding: 7px 12px; font-size: 12px; min-width: 240px; max-width: 340px;
      outline: none;
    }
    select.species-select:focus { border-color: var(--amber-400); }

    /* Scrubber */
    .scrubber-head {
      display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 10px; margin-bottom: 10px;
    }
    .play-btn {
      width: 38px; height: 38px; border-radius: 10px; border: none;
      background: var(--amber-500); color: var(--forest-950); font-weight: 700; font-size: 15px;
      cursor: pointer; display: flex; align-items: center; justify-content: center; flex-shrink: 0;
    }
    .play-btn:hover { background: var(--amber-400); }
    .legend {
      display: flex; align-items: center; gap: 10px; font-size: 11px; color: var(--text-muted);
      background: rgba(11,18,14,0.8); padding: 6px 10px; border-radius: 10px; border: 1px solid var(--forest-800);
    }
    .swatch { display: inline-block; width: 10px; height: 10px; border-radius: 2px; vertical-align: middle; margin-right: 4px; }

    input[type=range].season-slider {
      -webkit-appearance: none; appearance: none; width: 100%; background: transparent; cursor: pointer;
    }
    input[type=range].season-slider::-webkit-slider-runnable-track {
      height: 8px; border-radius: 999px;
      background: linear-gradient(90deg, #1e3a8a 0%, #15803d 30%, #f59e0b 58%, #d97706 78%, #1d4ed8 100%);
      border: 1px solid rgba(255,255,255,0.12);
    }
    input[type=range].season-slider::-webkit-slider-thumb {
      -webkit-appearance: none; appearance: none;
      width: 20px; height: 20px; border-radius: 50%;
      background: var(--amber-400); border: 3px solid var(--forest-950);
      box-shadow: 0 0 0 2px var(--amber-400), 0 3px 8px rgba(0,0,0,0.6);
      margin-top: -7px;
    }
    .month-ticks {
      display: grid; grid-template-columns: repeat(12, 1fr); margin-top: 6px; text-align: center;
    }
    .month-ticks button {
      border: none; background: transparent; color: var(--text-dim); font-size: 10px;
      padding: 3px 0; cursor: pointer; border-radius: 4px;
    }
    .month-ticks button:hover { color: var(--amber-200); }
    .month-ticks button.active { color: var(--amber-400); font-weight: 700; }

    /* Map */
    #map-wrapper { width: 100%; aspect-ratio: 16 / 10; position: relative; }
    #usa-map-svg { width: 100%; height: 100%; display: block; user-select: none; }
    .state-path {
      stroke: #0b120e; stroke-width: 1px; stroke-linejoin: round; cursor: pointer;
      transition: fill 0.28s ease, opacity 0.24s ease, stroke-width 0.15s ease;
    }
    .state-path:hover { filter: brightness(1.18); stroke: #fef3c7; stroke-width: 1.7px; }
    .state-path.selected-state { stroke: #fbbf24; stroke-width: 2.4px; filter: drop-shadow(0 0 8px rgba(251,191,36,0.45)); }
    .state-path.dimmed-state { opacity: 0.22; }
    .obs-pin { cursor: pointer; transition: transform 0.15s ease; }
    .obs-pin:hover { filter: brightness(1.25); }

    .pills-grid {
      display: grid; grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); gap: 7px; margin-top: 10px;
    }
    .region-pill {
      text-align: left; background: var(--forest-950); border: 1px solid var(--forest-800);
      border-radius: 10px; padding: 7px 10px; color: var(--text-main); cursor: pointer;
      font-size: 11px; display: flex; align-items: center; gap: 7px; transition: all 0.15s ease;
    }
    .region-pill:hover { border-color: var(--amber-400); background: var(--forest-850); }
    .region-pill.active { border-color: var(--amber-400); background: rgba(245,158,11,0.14); }
    .region-dot { width: 9px; height: 9px; border-radius: 50%; flex-shrink: 0; }

    /* Sidebar Drawer */
    .drawer { position: sticky; top: 76px; max-height: calc(100vh - 96px); overflow-y: auto; }
    .drawer h2 { font-size: 20px; color: var(--amber-50); }
    .sci-name { font-style: italic; font-size: 13px; color: var(--amber-300); margin-top: 2px; }
    .section-title {
      font-size: 10px; text-transform: uppercase; letter-spacing: 0.08em; color: var(--text-dim);
      margin: 14px 0 6px;
    }
    .sparkline {
      display: grid; grid-template-columns: repeat(12, 1fr); gap: 3px; align-items: end;
      height: 54px; padding: 8px 6px 4px; background: var(--forest-950);
      border: 1px solid var(--forest-800); border-radius: 10px;
    }
    .spark-col { display: flex; flex-direction: column; align-items: center; gap: 3px; height: 100%; justify-content: flex-end; }
    .spark-bar { width: 100%; border-radius: 3px 3px 0 0; min-height: 3px; transition: height 0.2s ease; }
    .spark-lbl { font-size: 8px; color: var(--text-dim); }
    .spark-col.active .spark-lbl { color: var(--amber-400); font-weight: 700; }

    .chip-row { display: flex; flex-wrap: wrap; gap: 5px; }
    .chip {
      font-size: 11px; padding: 3px 8px; border-radius: 7px;
      background: var(--forest-950); border: 1px solid var(--forest-700); color: var(--emerald-200);
    }
    .trait-grid {
      display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 6px;
    }
    .trait-box {
      background: var(--forest-950); border: 1px solid var(--forest-800); border-radius: 9px; padding: 7px 9px;
    }
    .trait-k { font-size: 9px; text-transform: uppercase; letter-spacing: 0.06em; color: var(--text-dim); }
    .trait-v { font-size: 12px; color: var(--amber-100); font-weight: 600; margin-top: 2px; }

    .lookalike-mini {
      background: rgba(244, 63, 94, 0.08); border: 1px solid rgba(244, 63, 94, 0.28);
      border-radius: 10px; padding: 9px 10px; margin-bottom: 7px;
    }
    .lookalike-mini.harmless {
      background: rgba(52, 211, 153, 0.06); border-color: rgba(52, 211, 153, 0.25);
    }

    /* Tooltip */
    #map-tooltip {
      position: fixed; pointer-events: none; z-index: 60; display: none;
      background: rgba(11, 18, 14, 0.96); border: 1px solid rgba(245,158,11,0.45);
      border-radius: 10px; padding: 9px 11px; font-size: 11px; max-width: 240px;
      box-shadow: 0 12px 26px rgba(0,0,0,0.55);
    }

    /* Directory & Safety Views */
    .dir-grid {
      display: grid; grid-template-columns: repeat(auto-fill, minmax(310px, 1fr)); gap: 14px; margin-top: 14px;
    }
    .safety-split {
      display: grid; grid-template-columns: repeat(auto-fit, minmax(340px, 1fr)); gap: 16px; margin-bottom: 18px;
    }
    .diagram-box {
      background: var(--forest-950); border: 1px solid var(--forest-800); border-radius: 12px;
      padding: 14px; display: flex; align-items: center; gap: 14px;
    }
    table.compare {
      width: 100%; border-collapse: collapse; font-size: 12px;
    }
    table.compare th {
      text-align: left; padding: 10px 12px; background: var(--forest-950);
      color: var(--text-muted); font-size: 10px; text-transform: uppercase; letter-spacing: 0.06em;
      border-bottom: 1px solid var(--forest-800);
    }
    table.compare td {
      padding: 10px 12px; border-bottom: 1px solid rgba(28,46,36,0.7); vertical-align: top;
    }
    .btn-link {
      border: 1px solid var(--forest-700); background: var(--forest-800); color: var(--amber-200);
      border-radius: 8px; padding: 6px 11px; font-size: 11px; font-weight: 600; cursor: pointer;
    }
    .btn-link:hover { border-color: var(--amber-400); color: #fff; }
  </style>
</head>
<body>
  <div id="map-tooltip"></div>

  <header>
    <div class="header-inner">
      <div class="brand">
        <div class="emblem" id="header-emblem"></div>
        <div>
          <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap;">
            <h1 id="header-title">__PAGE_TITLE__</h1>
            <span id="header-cat-badge" class="badge badge-amber mono">Nature Atlas</span>
          </div>
          <div class="brand-sub" id="header-subtitle">Biogeographic Range, Seasonality Heatmap &amp; Morphological Safety Guide</div>
        </div>
      </div>
      <nav class="tabs">
        <button id="tab-atlas" onclick="switchView('atlas')">Interactive Map &amp; Seasonality</button>
        <button id="tab-species" onclick="switchView('species')">Stashed Species (<span id="species-count">0</span>)</button>
        <button id="tab-safety" onclick="switchView('safety')">ID &amp; Look-Alike Safety</button>
      </nav>
    </div>
  </header>

  <main>
    <!-- VIEW 1: INTERACTIVE ATLAS -->
    <section id="view-atlas" class="atlas-grid">
      <div class="stack">
        <!-- Controls -->
        <div class="card controls-bar">
          <div>
            <div class="control-label mono">Map Visualization Layer</div>
            <div class="segmented">
              <button id="mode-regions" class="active" onclick="setMapMode('regions')">Biogeographic Range</button>
              <button id="mode-seasonality" onclick="setMapMode('seasonality')">Live Seasonality Heatmap</button>
            </div>
          </div>
          <div id="species-filter-wrap">
            <div class="control-label mono">Species Range Filter</div>
            <select id="species-select" class="species-select" onchange="selectSpecimen(this.value)"></select>
          </div>
        </div>

        <!-- 12-Month Scrubber -->
        <div class="card">
          <div class="scrubber-head">
            <div style="display:flex;align-items:center;gap:12px;">
              <button id="play-btn" class="play-btn" onclick="togglePlay()" title="Play/Pause 12-Month Cycle">&#9654;</button>
              <div>
                <h2 id="month-headline" class="serif" style="font-size:16px;color:var(--amber-300);">July</h2>
                <div id="month-summary" style="font-size:11px;color:var(--text-muted);margin-top:2px;"></div>
              </div>
            </div>
            <div class="legend mono">
              <span><span class="swatch" style="background:#18261e;border:1px solid #284133;"></span>Dormant</span>
              <span><span class="swatch" style="background:#4d6b3c;"></span>Sporadic</span>
              <span><span class="swatch" style="background:#d97706;"></span>Active</span>
              <span><span class="swatch" style="background:#fbbf24;box-shadow:0 0 6px #fbbf24;"></span>Peak</span>
            </div>
          </div>
          <input id="month-slider" class="season-slider" type="range" min="0" max="11" step="1" value="6" oninput="setMonth(+this.value)" />
          <div class="month-ticks mono" id="month-ticks"></div>
        </div>

        <!-- Map -->
        <div class="card">
          <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:8px;gap:8px;">
            <span id="map-mode-badge" class="badge badge-muted mono">Biogeographic Range View</span>
            <button class="btn-link mono" onclick="clearStateSelection()">Reset Focus</button>
          </div>
          <div id="map-wrapper">
            <svg id="usa-map-svg" viewBox="0 0 975 610" preserveAspectRatio="xMidYMid meet"></svg>
          </div>
          <div style="margin-top:12px;padding-top:12px;border-top:1px solid var(--forest-800);">
            <div class="control-label mono">Biogeographic Regions &amp; Non-US Range</div>
            <div id="region-pills" class="pills-grid"></div>
          </div>
        </div>
      </div>

      <!-- Sidebar Drawer -->
      <aside class="card drawer" id="field-guide-drawer"></aside>
    </section>

    <!-- VIEW 2: SPECIES DIRECTORY -->
    <section id="view-species" class="hidden">
      <div class="card controls-bar">
        <div>
          <h2 class="serif" style="font-size:22px;color:var(--amber-50);">Stashed Nature Directory</h2>
          <div style="font-size:12px;color:var(--text-muted);margin-top:4px;">All identified natural specimens with structured biogeography, seasonality, and safety profiles.</div>
        </div>
        <div class="segmented" id="dir-filters"></div>
      </div>
      <div id="directory-grid" class="dir-grid"></div>
    </section>

    <!-- VIEW 3: SAFETY & LOOKALIKES -->
    <section id="view-safety" class="hidden"></section>
  </main>

  <script>
    const SPECIMENS = __SPECIMENS_JSON__;
    const INITIAL_FOCUSED_ID = __FOCUSED_ID__;
    const INITIAL_TAB = __INITIAL_TAB__;

    const MONTH_NAMES = ['January','February','March','April','May','June','July','August','September','October','November','December'];
    const MONTH_SHORT = ['JAN','FEB','MAR','APR','MAY','JUN','JUL','AUG','SEP','OCT','NOV','DEC'];

    const FIPS_TO_ABBR = {
      '01':'AL','02':'AK','04':'AZ','05':'AR','06':'CA','08':'CO','09':'CT','10':'DE','11':'DC','12':'FL',
      '13':'GA','15':'HI','16':'ID','17':'IL','18':'IN','19':'IA','20':'KS','21':'KY','22':'LA','23':'ME',
      '24':'MD','25':'MA','26':'MI','27':'MN','28':'MS','29':'MO','30':'MT','31':'NE','32':'NV','33':'NH',
      '34':'NJ','35':'NM','36':'NY','37':'NC','38':'ND','39':'OH','40':'OK','41':'OR','42':'PA','44':'RI',
      '45':'SC','46':'SD','47':'TN','48':'TX','49':'UT','50':'VT','51':'VA','53':'WA','54':'WV','55':'WI','56':'WY'
    };
    const ABBR_TO_NAME = {
      AL:'Alabama',AK:'Alaska',AZ:'Arizona',AR:'Arkansas',CA:'California',CO:'Colorado',CT:'Connecticut',DE:'Delaware',
      DC:'District of Columbia',FL:'Florida',GA:'Georgia',HI:'Hawaii',ID:'Idaho',IL:'Illinois',IN:'Indiana',IA:'Iowa',
      KS:'Kansas',KY:'Kentucky',LA:'Louisiana',ME:'Maine',MD:'Maryland',MA:'Massachusetts',MI:'Michigan',MN:'Minnesota',
      MS:'Mississippi',MO:'Missouri',MT:'Montana',NE:'Nebraska',NV:'Nevada',NH:'New Hampshire',NJ:'New Jersey',NM:'New Mexico',
      NY:'New York',NC:'North Carolina',ND:'North Dakota',OH:'Ohio',OK:'Oklahoma',OR:'Oregon',PA:'Pennsylvania',RI:'Rhode Island',
      SC:'South Carolina',SD:'South Dakota',TN:'Tennessee',TX:'Texas',UT:'Utah',VT:'Vermont',VA:'Virginia',WA:'Washington',
      WV:'West Virginia',WI:'Wisconsin',WY:'Wyoming'
    };

    const MACRO_REGIONS = {
      'NA-NE':  { name: 'Northeast & Mid-Atlantic', color: '#38bdf8', states: ['ME','NH','VT','MA','RI','CT','NY','NJ','PA','DE','MD','DC'] },
      'NA-SE':  { name: 'Southeast & Appalachians', color: '#f59e0b', states: ['VA','WV','NC','SC','GA','TN','KY','AL','AR'] },
      'NA-GULF':{ name: 'Gulf Coast & Subtropical', color: '#fb7185', states: ['FL','LA','MS','TX'] },
      'NA-MW':  { name: 'Upper Midwest & Great Lakes', color: '#eab308', states: ['MN','WI','MI','IL','IN','OH','IA','MO','ND','SD','NE','KS'] },
      'NA-PNW': { name: 'Pacific Northwest', color: '#34d399', states: ['WA','OR'] },
      'NA-AK':  { name: 'Alaska & Subarctic', color: '#60a5fa', states: ['AK'] },
      'NA-CA':  { name: 'California & Coastal West', color: '#f97316', states: ['CA'] },
      'NA-MTN': { name: 'Rocky Mountains', color: '#a78bfa', states: ['MT','ID','WY','CO','UT'] },
      'NA-SW':  { name: 'Southwest & Sky Islands', color: '#ec4899', states: ['AZ','NM','NV','OK'] }
    };

    const STATE_TO_MACRO = {};
    Object.entries(MACRO_REGIONS).forEach(([k, v]) => v.states.forEach(s => STATE_TO_MACRO[s] = k));

    let state = {
      view: INITIAL_TAB || 'atlas',
      mapMode: 'regions',
      selectedSpecimenId: INITIAL_FOCUSED_ID || (SPECIMENS[0] ? SPECIMENS[0].id : 'all'),
      month: new Date().getMonth(),
      playing: false,
      playTimer: null,
      selectedStateAbbr: null,
      selectedMacro: null,
      dirFilter: 'all',
      projection: null
    };

    function esc(s) {
      return String(s ?? '').replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;');
    }

    function activeSpecimens() {
      if (state.selectedSpecimenId === 'all') return SPECIMENS;
      const found = SPECIMENS.find(s => s.id === state.selectedSpecimenId);
      return found ? [found] : SPECIMENS;
    }

    function primarySpecimen() {
      return SPECIMENS.find(s => s.id === state.selectedSpecimenId) || SPECIMENS[0] || null;
    }

    function expandUSStates(specimen) {
      const out = new Set();
      const regs = (specimen.nature && specimen.nature.biogeography && specimen.nature.biogeography.regions) || [];
      regs.forEach(code => {
        const up = String(code).trim().toUpperCase();
        if (up.startsWith('US-') && up.length === 5) {
          out.add(up.slice(3));
        } else if (ABBR_TO_NAME[up]) {
          out.add(up);
        } else if (MACRO_REGIONS[up]) {
          MACRO_REGIONS[up].states.forEach(s => out.add(s));
        }
      });
      return out;
    }

    function nonUSRegions(specimen) {
      const regs = (specimen.nature && specimen.nature.biogeography && specimen.nature.biogeography.regions) || [];
      return regs.filter(r => {
        const up = String(r).trim().toUpperCase();
        return !up.startsWith('US-') && !ABBR_TO_NAME[up] && !MACRO_REGIONS[up];
      });
    }

    function intensityForStateMonth(specimen, abbr, monthIdx) {
      const inRange = expandUSStates(specimen);
      if (inRange.size > 0 && !inRange.has(abbr)) return 0;
      const seas = specimen.nature && specimen.nature.seasonality;
      if (!seas) return inRange.has(abbr) ? 2 : 0;
      const macro = STATE_TO_MACRO[abbr];
      if (seas.regional_seasons) {
        if (seas.regional_seasons['US-' + abbr] && seas.regional_seasons['US-' + abbr].length === 12) {
          return Number(seas.regional_seasons['US-' + abbr][monthIdx]) || 0;
        }
        if (macro && seas.regional_seasons[macro] && seas.regional_seasons[macro].length === 12) {
          return Number(seas.regional_seasons[macro][monthIdx]) || 0;
        }
      }
      if (seas.north_months && seas.north_months.length === 12) {
        return Number(seas.north_months[monthIdx]) || 0;
      }
      return inRange.has(abbr) ? 2 : 0;
    }

    function heatColor(level) {
      if (level >= 3) return '#fbbf24';
      if (level === 2) return '#d97706';
      if (level === 1) return '#4d6b3c';
      return '#18261e';
    }

    function safetyBadgeClass(status) {
      const s = String(status || '').toLowerCase();
      if (s.includes('deadly') || s.includes('toxic') || s.includes('venom')) return 'badge-rose';
      if (s.includes('edible') && !s.includes('inedible')) return 'badge-emerald';
      if (s.includes('caution') || s.includes('inedible')) return 'badge-amber';
      return 'badge-muted';
    }

    function categoryEmblemSVG(cat) {
      const c = String(cat || '').toLowerCase();
      if (c === 'mushroom') {
        return '<svg width="22" height="22" viewBox="0 0 32 32" fill="none"><path d="M5 12C5 7.5 10 5 16 5C22 5 27 7.5 27 12C27 14.5 22.5 15.5 20 19.5C18.5 22 18 25.5 18 27H14C14 25.5 13.5 22 12 19.5C9.5 15.5 5 14.5 5 12Z" fill="currentColor" fill-opacity="0.25" stroke="currentColor" stroke-width="2"/><path d="M9 13.5C11.5 15 13.5 18 14.5 21M23 13.5C20.5 15 18.5 18 17.5 21M16 13V22" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg>';
      }
      if (c === 'tree' || c === 'plant') {
        return '<svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M12 22V12"/><path d="M12 12C7 12 4 8.5 4 4C8.5 4 12 7 12 12Z" fill="currentColor" fill-opacity="0.25"/><path d="M12 15C16.5 15 20 12 20 7.5C15.5 7.5 12 10.5 12 15Z" fill="currentColor" fill-opacity="0.25"/></svg>';
      }
      return '<svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="12" cy="12" r="9" fill="currentColor" fill-opacity="0.2"/><path d="M8 12l3 3 5-6"/></svg>';
    }

    function switchView(v) {
      state.view = v;
      ['atlas','species','safety'].forEach(id => {
        document.getElementById('view-' + id).classList.toggle('hidden', id !== v);
        document.getElementById('tab-' + id).classList.toggle('active', id === v);
      });
      if (v === 'species') renderDirectory();
      if (v === 'safety') renderSafetyView();
    }

    function setMapMode(mode) {
      state.mapMode = mode;
      document.getElementById('mode-regions').classList.toggle('active', mode === 'regions');
      document.getElementById('mode-seasonality').classList.toggle('active', mode === 'seasonality');
      document.getElementById('map-mode-badge').textContent =
        mode === 'regions' ? 'Biogeographic Range View' : 'Live Seasonality Heatmap — ' + MONTH_NAMES[state.month];
      updateMapColors();
    }

    function selectSpecimen(id) {
      state.selectedSpecimenId = id;
      state.selectedStateAbbr = null;
      state.selectedMacro = null;
      const sel = document.getElementById('species-select');
      if (sel.value !== id) sel.value = id;
      const p = primarySpecimen();
      if (p && p.nature) {
        document.getElementById('header-title').textContent = p.nature.common_name || p.title;
        document.getElementById('header-cat-badge').textContent = (p.nature.category || 'Nature').toUpperCase();
        document.getElementById('header-emblem').innerHTML = categoryEmblemSVG(p.nature.category);
      }
      renderRegionPills();
      updateMapColors();
      renderDrawer();
      if (state.view === 'safety') renderSafetyView();
    }

    function setMonth(m) {
      state.month = m;
      document.getElementById('month-slider').value = String(m);
      if (state.mapMode !== 'seasonality') setMapMode('seasonality');
      renderMonthHeader();
      updateMapColors();
      renderDrawer();
    }

    function togglePlay() {
      state.playing = !state.playing;
      const btn = document.getElementById('play-btn');
      btn.innerHTML = state.playing ? '&#10074;&#10074;' : '&#9654;';
      if (state.playing) {
        if (state.mapMode !== 'seasonality') setMapMode('seasonality');
        state.playTimer = setInterval(() => setMonth((state.month + 1) % 12), 950);
      } else {
        clearInterval(state.playTimer);
      }
    }

    function clearStateSelection() {
      state.selectedStateAbbr = null;
      state.selectedMacro = null;
      renderRegionPills();
      updateMapColors();
      renderDrawer();
    }

    function renderMonthHeader() {
      const p = primarySpecimen();
      const act = (p && p.nature && p.nature.seasonality && p.nature.seasonality.activity_type) || 'activity';
      document.getElementById('month-headline').textContent = MONTH_NAMES[state.month] + ' — ' + act.replace(/_/g,' ');
      const notes = (p && p.nature && p.nature.seasonality && p.nature.seasonality.regional_notes) ||
        'Scrub across the 12-month calendar to animate seasonal intensity across regions.';
      document.getElementById('month-summary').textContent = notes;
      document.getElementById('map-mode-badge').textContent =
        state.mapMode === 'regions' ? 'Biogeographic Range View' : 'Live Seasonality Heatmap — ' + MONTH_NAMES[state.month];
      document.querySelectorAll('#month-ticks button').forEach((b, i) => b.classList.toggle('active', i === state.month));
    }

    function renderRegionPills() {
      const container = document.getElementById('region-pills');
      const specs = activeSpecimens();
      const activeUS = new Set();
      const extraRegions = new Set();
      specs.forEach(s => {
        expandUSStates(s).forEach(st => activeUS.add(st));
        nonUSRegions(s).forEach(r => extraRegions.add(r));
      });

      let html = '';
      Object.entries(MACRO_REGIONS).forEach(([code, info]) => {
        const hit = info.states.some(st => activeUS.has(st));
        if (!hit && activeUS.size > 0) return;
        const isSel = state.selectedMacro === code;
        html += `<button class="region-pill ${isSel ? 'active' : ''}" onclick="toggleMacro('${code}')">
          <span class="region-dot" style="background:${info.color};"></span>
          <span>${esc(info.name)}</span>
        </button>`;
      });
      extraRegions.forEach(r => {
        html += `<div class="region-pill" style="cursor:default;"><span class="region-dot" style="background:var(--emerald-400);"></span><span>${esc(r)}</span></div>`;
      });
      container.innerHTML = html || '<div style="font-size:11px;color:var(--text-dim);">No regional codes recorded yet.</div>';
    }

    function toggleMacro(code) {
      state.selectedMacro = state.selectedMacro === code ? null : code;
      state.selectedStateAbbr = null;
      renderRegionPills();
      updateMapColors();
      renderDrawer();
    }

    function updateMapColors() {
      const specs = activeSpecimens();
      const paths = document.querySelectorAll('.state-path');
      paths.forEach(el => {
        const abbr = el.getAttribute('data-abbr');
        let maxLevel = 0;
        let inAnyRange = false;
        specs.forEach(sp => {
          const stSet = expandUSStates(sp);
          if (stSet.has(abbr)) inAnyRange = true;
          const lv = intensityForStateMonth(sp, abbr, state.month);
          if (lv > maxLevel) maxLevel = lv;
        });

        let fill = '#18261e';
        if (state.mapMode === 'seasonality') {
          fill = heatColor(maxLevel);
        } else if (inAnyRange) {
          const macro = STATE_TO_MACRO[abbr];
          fill = (macro && MACRO_REGIONS[macro]) ? MACRO_REGIONS[macro].color : '#f59e0b';
        }
        el.style.fill = fill;

        const macro = STATE_TO_MACRO[abbr];
        const dimmed = (state.selectedMacro && macro !== state.selectedMacro) ||
                       (state.selectedStateAbbr && abbr !== state.selectedStateAbbr);
        el.classList.toggle('dimmed-state', Boolean(dimmed));
        el.classList.toggle('selected-state', state.selectedStateAbbr === abbr);
      });
    }

    function renderDrawer() {
      const drawer = document.getElementById('field-guide-drawer');
      const p = primarySpecimen();
      if (!p || !p.nature) {
        drawer.innerHTML = '<div style="color:var(--text-muted);font-size:13px;">No structured nature data found.</div>';
        return;
      }
      const n = p.nature;
      const safety = n.safety || {};
      const bio = n.biogeography || {};
      const seas = n.seasonality || {};
      const morph = n.morphology || {};

      let months = (seas.north_months && seas.north_months.length === 12) ? seas.north_months : Array(12).fill(0);
      let scopeLabel = 'Northern Hemisphere';
      if (state.selectedStateAbbr) {
        const stName = ABBR_TO_NAME[state.selectedStateAbbr] || state.selectedStateAbbr;
        const inRange = expandUSStates(p).has(state.selectedStateAbbr);
        const macro = STATE_TO_MACRO[state.selectedStateAbbr];
        const hasStateCurve = Boolean(seas.regional_seasons && seas.regional_seasons['US-' + state.selectedStateAbbr] && seas.regional_seasons['US-' + state.selectedStateAbbr].length === 12);
        const hasMacroCurve = Boolean(macro && seas.regional_seasons && seas.regional_seasons[macro] && seas.regional_seasons[macro].length === 12);
        if (!inRange) {
          scopeLabel = stName + ' — outside range';
        } else if (hasStateCurve) {
          scopeLabel = stName;
        } else if (hasMacroCurve) {
          scopeLabel = stName + ' — ' + MACRO_REGIONS[macro].name;
        } else {
          scopeLabel = stName + ' — NH general';
        }
        months = MONTH_SHORT.map((_, i) => intensityForStateMonth(p, state.selectedStateAbbr, i));
      } else if (state.selectedMacro) {
        const mName = MACRO_REGIONS[state.selectedMacro].name;
        if (seas.regional_seasons && seas.regional_seasons[state.selectedMacro] && seas.regional_seasons[state.selectedMacro].length === 12) {
          scopeLabel = mName;
          months = seas.regional_seasons[state.selectedMacro];
        } else {
          scopeLabel = mName + ' — NH general';
        }
      }

      const sparkHTML = months.map((lv, i) => {
        const h = lv === 0 ? 4 : lv === 1 ? 14 : lv === 2 ? 26 : 38;
        return `<div class="spark-col ${i === state.month ? 'active' : ''}" onclick="setMonth(${i})" style="cursor:pointer;">
          <div class="spark-bar" style="height:${h}px;background:${heatColor(lv)};"></div>
          <span class="spark-lbl mono">${MONTH_SHORT[i][0]}</span>
        </div>`;
      }).join('');

      const traitsHTML = Object.entries(morph.traits || {}).map(([k, v]) =>
        `<div class="trait-box"><div class="trait-k mono">${esc(k.replace(/_/g,' '))}</div><div class="trait-v">${esc(String(v).replace(/_/g,' '))}</div></div>`
      ).join('');

      const lookalikesHTML = (morph.lookalikes || []).map(l => {
        const isSafe = String(l.toxicity || '').toLowerCase() === 'harmless' || String(l.toxicity || '').toLowerCase() === 'edible';
        return `<div class="lookalike-mini ${isSafe ? 'harmless' : ''}">
          <div style="display:flex;justify-content:space-between;align-items:center;gap:6px;">
            <strong style="font-size:12px;color:var(--amber-50);">${esc(l.name)}</strong>
            ${l.toxicity ? `<span class="badge ${safetyBadgeClass(l.toxicity)} mono">${esc(l.toxicity)}</span>` : ''}
          </div>
          ${l.distinguisher ? `<div style="font-size:11px;color:var(--text-muted);margin-top:4px;">${esc(l.distinguisher)}</div>` : ''}
        </div>`;
      }).join('');

      const elevText = (bio.elevation_m && bio.elevation_m.length === 2)
        ? `${bio.elevation_m[0]}–${bio.elevation_m[1]} m` : null;

      drawer.innerHTML = `
        <div>
          <div style="display:flex;justify-content:space-between;align-items:flex-start;gap:8px;">
            <div>
              <h2>${esc(n.common_name || p.title)}</h2>
              ${n.scientific_name ? `<div class="sci-name">${esc(n.scientific_name)}</div>` : ''}
            </div>
            ${safety.status ? `<span class="badge ${safetyBadgeClass(safety.status)} mono">${esc(safety.status.replace(/_/g,' '))}</span>` : ''}
          </div>
          ${safety.edibility_note ? `<div style="font-size:12px;color:var(--emerald-200);margin-top:8px;">${esc(safety.edibility_note)}</div>` : ''}
          ${safety.caution ? `<div style="font-size:11px;color:var(--rose-300);margin-top:4px;">Caution: ${esc(safety.caution.replace(/_/g,' '))}</div>` : ''}

          <div class="section-title mono">12-Month Seasonality (${esc(scopeLabel)})</div>
          <div class="sparkline">${sparkHTML}</div>
          ${seas.regional_notes ? `<div style="font-size:11px;color:var(--text-muted);margin-top:6px;">${esc(seas.regional_notes)}</div>` : ''}

          ${(bio.ecoregions && bio.ecoregions.length) || elevText ? `
            <div class="section-title mono">Biogeography &amp; Habitat</div>
            <div class="chip-row">
              ${elevText ? `<span class="chip mono">Elev: ${esc(elevText)}</span>` : ''}
              ${(bio.ecoregions || []).map(e => `<span class="chip">${esc(e.replace(/_/g,' '))}</span>`).join('')}
              ${(bio.habitat || []).map(h => `<span class="chip">${esc(h)}</span>`).join('')}
            </div>
          ` : ''}

          ${traitsHTML ? `<div class="section-title mono">Morphological Traits</div><div class="trait-grid">${traitsHTML}</div>` : ''}

          ${(morph.key_features && morph.key_features.length) ? `
            <div class="section-title mono">Key Field Marks</div>
            <ul style="margin:0;padding-left:16px;font-size:12px;color:var(--text-main);line-height:1.45;">
              ${morph.key_features.map(f => `<li>${esc(f)}</li>`).join('')}
            </ul>
          ` : ''}

          ${lookalikesHTML ? `
            <div style="display:flex;justify-content:space-between;align-items:center;margin-top:14px;margin-bottom:6px;">
              <span class="section-title mono" style="margin:0;">Look-Alike Warnings</span>
              <button class="btn-link" onclick="switchView('safety')">Full Safety Guide &rarr;</button>
            </div>
            ${lookalikesHTML}
          ` : ''}
        </div>
      `;
    }

    function setDirFilter(cat, btn) {
      state.dirFilter = cat;
      document.querySelectorAll('#dir-filters button').forEach(b => b.classList.remove('active'));
      if (btn) btn.classList.add('active');
      renderDirectory();
    }

    function renderDirectory() {
      const grid = document.getElementById('directory-grid');
      const list = SPECIMENS.filter(s => {
        if (state.dirFilter === 'all') return true;
        return String((s.nature && s.nature.category) || '').toLowerCase() === state.dirFilter;
      });
      grid.innerHTML = list.map(s => {
        const n = s.nature || {};
        const regions = (n.biogeography && n.biogeography.regions) || [];
        const lookCount = (n.morphology && n.morphology.lookalikes && n.morphology.lookalikes.length) || 0;
        return `<div class="card" style="display:flex;flex-direction:column;justify-content:space-between;gap:10px;">
          <div>
            <div style="display:flex;justify-content:space-between;gap:8px;align-items:flex-start;">
              <div>
                <h3 class="serif" style="font-size:17px;color:var(--amber-50);">${esc(n.common_name || s.title)}</h3>
                ${n.scientific_name ? `<div class="sci-name">${esc(n.scientific_name)}</div>` : ''}
              </div>
              <span class="badge ${safetyBadgeClass(n.safety && n.safety.status)} mono">${esc((n.safety && n.safety.status || n.category || 'nature').replace(/_/g,' '))}</span>
            </div>
            <div class="chip-row" style="margin-top:10px;">
              ${regions.slice(0, 8).map(r => `<span class="chip mono">${esc(r)}</span>`).join('')}
              ${regions.length > 8 ? `<span class="chip mono">+${regions.length - 8}</span>` : ''}
            </div>
          </div>
          <div style="display:flex;justify-content:space-between;align-items:center;padding-top:10px;border-top:1px solid var(--forest-800);">
            <span style="font-size:11px;color:var(--text-dim);">${lookCount} look-alike${lookCount === 1 ? '' : 's'}</span>
            <div style="display:flex;gap:6px;">
              <button class="btn-link" onclick="selectSpecimen('${esc(s.id)}');switchView('atlas');">Focus on Map</button>
              <button class="btn-link" onclick="selectSpecimen('${esc(s.id)}');switchView('safety');">Safety</button>
            </div>
          </div>
        </div>`;
      }).join('') || '<div class="card" style="color:var(--text-muted);">No stashed specimens in this category yet.</div>';
    }

    function specimenAnatomySVG(nature) {
      const cat = String(nature.category || '').toLowerCase();
      const traits = (nature.morphology && nature.morphology.traits) || {};
      if (cat === 'mushroom') {
        const hym = String(traits.hymenium || traits.gills || '').toLowerCase();
        const isFalse = hym.includes('false') || hym.includes('ridge') || hym.includes('smooth');
        const isPore = hym.includes('pore') || hym.includes('tube');
        const under = isFalse
          ? '<path d="M45 55 Q72 68 82 95 M62 53 Q80 70 86 100 M155 55 Q128 68 118 95 M138 53 Q120 70 114 100" stroke="#d97706" stroke-width="2.5" stroke-linecap="round"/>'
          : isPore
          ? '<circle cx="65" cy="56" r="2.2" fill="#d97706"/><circle cx="76" cy="59" r="2.2" fill="#d97706"/><circle cx="124" cy="59" r="2.2" fill="#d97706"/><circle cx="135" cy="56" r="2.2" fill="#d97706"/>'
          : '<path d="M52 54 L84 70 M64 54 L86 70 M76 54 L88 70 M148 54 L116 70 M136 54 L114 70 M124 54 L112 70" stroke="#92400e" stroke-width="1.6"/>';
        const lbl = (traits.hymenium || 'MORPHOLOGY').replace(/_/g,' ').toUpperCase();
        return `<svg width="160" height="128" viewBox="0 0 200 150" fill="none" style="flex-shrink:0;">
          <path d="M25 48 C25 22, 75 18, 100 24 C125 18, 175 22, 175 48 C175 60, 132 68, 120 98 L118 132 L82 132 L80 98 C68 68, 25 60, 25 48 Z" fill="#fef9c3" stroke="#f59e0b" stroke-width="3.5"/>
          ${under}
          <text x="100" y="145" text-anchor="middle" fill="#fde68a" font-size="9.5" font-family="monospace">${esc(lbl)}</text>
        </svg>`;
      }
      return `<div style="width:96px;height:96px;border-radius:14px;background:rgba(251,191,36,0.12);border:1px solid rgba(251,191,36,0.35);display:flex;align-items:center;justify-content:center;color:var(--amber-400);flex-shrink:0;">${categoryEmblemSVG(cat)}</div>`;
    }

    function renderSafetyView() {
      const container = document.getElementById('view-safety');
      const p = primarySpecimen();
      if (!p || !p.nature) {
        container.innerHTML = '<div class="card">No specimen selected.</div>';
        return;
      }
      const n = p.nature;
      const morph = n.morphology || {};
      const lookalikes = morph.lookalikes || [];
      const traits = morph.traits || {};

      const lookCards = lookalikes.map(l => `
        <div class="card" style="border-color:rgba(244,63,94,0.38);">
          <div style="display:flex;justify-content:space-between;align-items:flex-start;gap:8px;margin-bottom:10px;">
            <div>
              <div class="mono" style="font-size:10px;text-transform:uppercase;color:var(--rose-400);">Look-Alike Species</div>
              <h3 class="serif" style="font-size:19px;color:var(--amber-50);margin-top:2px;">${esc(l.name)}</h3>
            </div>
            ${l.toxicity ? `<span class="badge ${safetyBadgeClass(l.toxicity)} mono">${esc(l.toxicity)}</span>` : ''}
          </div>
          <div style="font-size:13px;line-height:1.55;color:var(--text-main);background:var(--forest-950);border:1px solid var(--forest-800);border-radius:10px;padding:12px;">
            <strong style="color:var(--rose-300);">How to distinguish:</strong> ${esc(l.distinguisher || 'Compare habitat, underside, and interior flesh carefully.')}
          </div>
        </div>
      `).join('');

      const rowsHTML = Object.entries(traits).map(([k, v]) => `
        <tr>
          <td style="font-weight:600;color:var(--amber-200);">${esc(k.replace(/_/g,' '))}</td>
          <td>${esc(String(v).replace(/_/g,' '))}</td>
          ${lookalikes.map(l => `<td style="color:var(--text-muted);">${esc(l.distinguisher || '—')}</td>`).join('')}
        </tr>
      `).join('');

      container.innerHTML = `
        <div class="card" style="margin-bottom:16px;display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:12px;">
          <div>
            <span class="badge badge-rose mono">Field Safety &amp; Look-Alikes</span>
            <h2 class="serif" style="font-size:24px;color:var(--amber-50);margin-top:6px;">${esc(n.common_name || p.title)} ${n.scientific_name ? `<em style="color:var(--amber-300);font-weight:400;">(${esc(n.scientific_name)})</em>` : ''}</h2>
            <div style="font-size:12px;color:var(--text-muted);margin-top:4px;">Educational reference only — never consume wild fungi or plants without 100% positive in-person verification.</div>
          </div>
          <button class="btn-link" onclick="switchView('atlas')">&larr; Return to Interactive Map</button>
        </div>

        <div class="safety-split">
          <div class="card" style="border-color:rgba(251,191,36,0.4);">
            <div style="display:flex;justify-content:space-between;align-items:flex-start;gap:8px;margin-bottom:12px;">
              <div>
                <div class="mono" style="font-size:10px;text-transform:uppercase;color:var(--amber-400);">Identified Specimen Hallmarks</div>
                <h3 class="serif" style="font-size:19px;color:var(--amber-50);margin-top:2px;">${esc(n.common_name || p.title)}</h3>
              </div>
              <span class="badge ${safetyBadgeClass(n.safety && n.safety.status)} mono">${esc((n.safety && n.safety.status || 'unknown').replace(/_/g,' '))}</span>
            </div>
            <div class="diagram-box">
              ${specimenAnatomySVG(n)}
              <ul style="margin:0;padding-left:16px;font-size:12px;line-height:1.5;color:var(--text-main);">
                ${(morph.key_features || []).map(f => `<li>${esc(f)}</li>`).join('') || '<li>Review habitat, range, and morphological traits in Notes.</li>'}
              </ul>
            </div>
          </div>
          ${lookCards || '<div class="card" style="color:var(--text-muted);">No look-alikes recorded for this specimen.</div>'}
        </div>

        ${lookalikes.length ? `
          <div class="card" style="padding:0;overflow:hidden;">
            <div style="padding:12px 16px;border-bottom:1px solid var(--forest-800);font-weight:600;color:var(--amber-50);">Diagnostic Comparison Matrix</div>
            <div style="overflow-x:auto;">
              <table class="compare">
                <thead>
                  <tr>
                    <th>Trait</th>
                    <th style="color:var(--amber-300);">${esc(n.common_name || p.title)}</th>
                    ${lookalikes.map(l => `<th style="color:var(--rose-300);">${esc(l.name)}</th>`).join('')}
                  </tr>
                </thead>
                <tbody>
                  <tr>
                    <td style="font-weight:600;color:var(--amber-200);">Safety / Toxicity</td>
                    <td><span class="badge ${safetyBadgeClass(n.safety && n.safety.status)} mono">${esc((n.safety && n.safety.status || 'unknown').replace(/_/g,' '))}</span></td>
                    ${lookalikes.map(l => `<td><span class="badge ${safetyBadgeClass(l.toxicity)} mono">${esc(l.toxicity || 'unknown')}</span></td>`).join('')}
                  </tr>
                  ${rowsHTML}
                </tbody>
              </table>
            </div>
          </div>
        ` : ''}
      `;
    }

    function showTooltip(evt, html) {
      const tip = document.getElementById('map-tooltip');
      tip.innerHTML = html;
      tip.style.display = 'block';
      tip.style.left = Math.min(window.innerWidth - 260, evt.clientX + 14) + 'px';
      tip.style.top = Math.min(window.innerHeight - 120, evt.clientY + 14) + 'px';
    }
    function hideTooltip() { document.getElementById('map-tooltip').style.display = 'none'; }

    function drawOfflineTileMap() {
      const svg = document.getElementById('usa-map-svg');
      const grid = [
        ['AK',0,0],['ME',10,0],
        ['VT',9,1],['NH',10,1],
        ['WA',0,2],['ID',1,2],['MT',2,2],['ND',3,2],['MN',4,2],['WI',5,2],['MI',6,2],['NY',8,2],['MA',9,2],['RI',10,2],
        ['OR',0,3],['NV',1,3],['WY',2,3],['SD',3,3],['IA',4,3],['IL',5,3],['IN',6,3],['OH',7,3],['PA',8,3],['NJ',9,3],['CT',10,3],
        ['CA',0,4],['UT',1,4],['CO',2,4],['NE',3,4],['MO',4,4],['KY',5,4],['WV',6,4],['VA',7,4],['MD',8,4],['DE',9,4],
        ['AZ',1,5],['NM',2,5],['KS',3,5],['AR',4,5],['TN',5,5],['NC',6,5],['SC',7,5],
        ['OK',3,6],['LA',4,6],['MS',5,6],['AL',6,6],['GA',7,6],
        ['HI',0,7],['TX',3,7],['FL',7,7]
      ];
      let html = '';
      grid.forEach(([abbr, c, r]) => {
        const x = 60 + c * 78, y = 40 + r * 66;
        html += `<g>
          <rect class="state-path" data-abbr="${abbr}" x="${x}" y="${y}" width="70" height="58" rx="8"
            onclick="selectState('${abbr}')"
            onmousemove="onStateHover(event,'${abbr}')" onmouseleave="hideTooltip()"/>
          <text x="${x+35}" y="${y+34}" text-anchor="middle" fill="#f1f5f2" font-size="14" font-weight="600" style="pointer-events:none;">${abbr}</text>
        </g>`;
      });
      svg.innerHTML = html;
      updateMapColors();
    }

    function selectState(abbr) {
      state.selectedStateAbbr = state.selectedStateAbbr === abbr ? null : abbr;
      state.selectedMacro = null;
      renderRegionPills();
      updateMapColors();
      renderDrawer();
    }

    function onStateHover(evt, abbr) {
      const p = primarySpecimen();
      const lv = p ? intensityForStateMonth(p, abbr, state.month) : 0;
      const labels = ['Dormant / Outside Range', 'Sporadic', 'Active', 'Peak'];
      showTooltip(evt, `<strong style="color:var(--amber-300);">${esc(ABBR_TO_NAME[abbr] || abbr)}</strong>
        <div style="color:var(--text-muted);margin-top:3px;">${MONTH_NAMES[state.month]}: ${labels[lv] || labels[0]}</div>`);
    }

    async function initMap() {
      if (typeof d3 === 'undefined' || typeof topojson === 'undefined') {
        drawOfflineTileMap();
        return;
      }
      try {
        const res = await fetch('https://cdn.jsdelivr.net/npm/us-atlas@3/states-10m.json');
        if (!res.ok) throw new Error('us-atlas fetch failed');
        const us = await res.json();
        const svg = d3.select('#usa-map-svg');
        const projection = d3.geoAlbersUsa().scale(1280).translate([487, 305]);
        state.projection = projection;
        const path = d3.geoPath().projection(projection);
        const features = topojson.feature(us, us.objects.states).features;

        svg.selectAll('path.state-path')
          .data(features)
          .join('path')
          .attr('class', 'state-path')
          .attr('data-abbr', d => FIPS_TO_ABBR[String(d.id).padStart(2, '0')] || '')
          .attr('d', path)
          .on('click', (_, d) => {
            const abbr = FIPS_TO_ABBR[String(d.id).padStart(2, '0')];
            if (abbr) selectState(abbr);
          })
          .on('mousemove', (evt, d) => {
            const abbr = FIPS_TO_ABBR[String(d.id).padStart(2, '0')];
            if (abbr) onStateHover(evt, abbr);
          })
          .on('mouseleave', hideTooltip);

        // Plot user's own GPS-tagged Stash observations
        const gpsItems = SPECIMENS.filter(s => typeof s.lat === 'number' && typeof s.lon === 'number');
        const pins = svg.append('g').attr('class', 'obs-pins');
        gpsItems.forEach(s => {
          const pt = projection([s.lon, s.lat]);
          if (!pt) return;
          const g = pins.append('g')
            .attr('class', 'obs-pin')
            .attr('transform', `translate(${pt[0]},${pt[1]})`)
            .on('click', () => selectSpecimen(s.id))
            .on('mousemove', evt => showTooltip(evt,
              `<strong style="color:var(--emerald-300);">Your Observation</strong>
               <div style="margin-top:2px;">${esc((s.nature && s.nature.common_name) || s.title)}</div>`))
            .on('mouseleave', hideTooltip);
          g.append('circle').attr('r', 8).attr('fill', 'rgba(52, 211, 153, 0.28)');
          g.append('circle').attr('r', 4.5).attr('fill', '#34d399').attr('stroke', '#0b120e').attr('stroke-width', 1.5);
        });

        updateMapColors();
      } catch (e) {
        drawOfflineTileMap();
      }
    }

    function bootstrap() {
      document.getElementById('species-count').textContent = String(SPECIMENS.length);
      if (SPECIMENS.length <= 1) {
        document.getElementById('tab-species').classList.add('hidden');
        document.getElementById('species-filter-wrap').classList.add('hidden');
        if (state.view === 'species') state.view = 'atlas';
      } else {
        const catLabels = {
          mushroom: 'Mushrooms', plant: 'Plants', tree: 'Trees',
          bird: 'Birds', insect: 'Insects', wildlife: 'Wildlife'
        };
        const presentCats = Array.from(new Set(
          SPECIMENS.map(s => String((s.nature && s.nature.category) || '').toLowerCase()).filter(Boolean)
        ));
        const filtersEl = document.getElementById('dir-filters');
        if (presentCats.length > 1) {
          let fhtml = `<button class="active" onclick="setDirFilter('all', this)">All (${SPECIMENS.length})</button>`;
          presentCats.forEach(c => {
            const lbl = catLabels[c] || (c.charAt(0).toUpperCase() + c.slice(1));
            fhtml += `<button onclick="setDirFilter('${esc(c)}', this)">${esc(lbl)}</button>`;
          });
          filtersEl.innerHTML = fhtml;
        } else {
          filtersEl.classList.add('hidden');
        }
      }

      const ticks = document.getElementById('month-ticks');
      ticks.innerHTML = MONTH_SHORT.map((m, i) => `<button onclick="setMonth(${i})">${m}</button>`).join('');

      const sel = document.getElementById('species-select');
      let opts = SPECIMENS.length > 1 ? '<option value="all">All Stashed Nature Specimens (' + SPECIMENS.length + ')</option>' : '';
      SPECIMENS.forEach(s => {
        const label = (s.nature && s.nature.common_name) ? `${s.nature.common_name}${s.nature.scientific_name ? ' (' + s.nature.scientific_name + ')' : ''}` : s.title;
        opts += `<option value="${esc(s.id)}">${esc(label)}</option>`;
      });
      sel.innerHTML = opts;

      renderMonthHeader();
      selectSpecimen(state.selectedSpecimenId);
      switchView(state.view);
      initMap();
    }

    bootstrap();
  </script>
</body>
</html>
"""#
}
