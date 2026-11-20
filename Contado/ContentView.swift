//
//  ContentView.swift
//  Contado
//
//  Главный экран: карта на весь экран, переключатель режимов сверху и панель снизу.
//

import SwiftUI
import CoreLocation

struct ContentView: View {
    @State private var store = TrackStore()
    @State private var areas = AreaStore()
    @State private var mode: MapMode = .activities
    @State private var camera: MapCameraTarget = .home          // куда смотрит карта
    @State private var selectedID: String?                       // выбранная поездка или nil
    @State private var focusedSegment: Int?                      // кусок, выбранный в хронологии
    @State private var ridesHere: [String]?                      // поездки под нажатием на карту
    @State private var panelHeight: PresentationDetent = .height(130)   // при запуске опущена: главное — карта
    @State private var gapEdit: GapEdit?                         // пропуск, который сейчас восстанавливают
    @State private var gapRouting: Task<Void, Never>?            // текущий запрос пути для пропуска
    @State private var panelBeforeGap: PresentationDetent = .medium      // высота панели до правки на карте
    @State private var partEdit: PartEdit?                       // часть поездки, которую сейчас правят
    @State private var gapQueue: [Int] = []                      // «все пропуски подряд»: какие ещё впереди
    @State private var gapQueueTotal = 0                         // сколько всего в этом проходе (0 — не идём подряд)
    @State private var gapsOnly = false                          // в списке — только поездки с пропусками
    @State private var period = CalendarPeriod()                 // что выбрано в календаре
    @State private var showSettings = false                      // открыты настройки (шестерёнка наверху)
    @State private var offeredCountry: CatalogCountry?          // нажали на нескачанную страну — предлагаем скачать
    @State private var showCredit = true                         // подпись авторов карты при запуске
    @State private var recorder = RideRecorder.shared            // запись поездки (Recorder.swift)
    @State private var isSavingRecording = false                 // запись сохраняется как поездка
    @State private var recordingProblem: String?                 // почему запись не сохранилась
    @State private var locationOff = false                       // нажали Record, а геопозиция выключена
    @State private var askStop = false                           // нажали Stop: сохранить или выбросить
    @State private var panelFrame = PanelFrame()                 // где стоит опущенная панель — над ней Record
    @AppStorage(MapSettings.ferries) private var showFerries = true
    @AppStorage(MapSettings.relief) private var showRelief = true
    @AppStorage(MapAppearance.key) private var appearance = MapAppearance.standard

    private let panelSmall: PresentationDetent = .height(130)
    private let panelGap: PresentationDetent = .height(250)

    // Экран собран из двух частей: одна длинная цепочка модификаторов слишком тяжела для компилятора.
    var body: some View {
        screen
            // Из другого приложения прислали GPX («Поделиться» → Contado) — добавляем и открываем.
            .onOpenURL { url in openSharedFile(url) }
            // Выбрали другую область — камера летит туда.
            .onChange(of: areas.placeFocusID) {
                if mode == .places { resetCamera() }
            }
            // Области собраны заново (появились или поменялись границы) — камера летит к ним.
            .onChange(of: areas.regionsVersion) {
                if mode == .places { resetCamera() }
            }
            // Ленивая подготовка: контуры только для того, что сейчас на карте.
            .onChange(of: shownAreasKey, initial: true) {
                if mode == .places { areas.ensureOutlines(for: shownAreas) }
            }
            // Загрузка или импорт закончились — показываем всё и сразу, в фоне готовим Places,
            // чтобы к моменту, когда его откроют, всё было посчитано.
            .onChange(of: store.isBusy) {
                if !store.isBusy {
                    resetCamera()
                    areas.start(tracks: store.tracks)
                }
            }
            // Восстановили пропуск или поправили поездку — Places пересчитывает её.
            // Куски могли поменяться — выбор куска снимаем.
            .onChange(of: store.restoredVersion) {
                focusedSegment = nil
                if !store.isBusy { areas.start(tracks: store.tracks) }
            }
            // Границы коммун загружены (или скачали ещё страну) — подбираем названия поездкам без них.
            .onChange(of: areas.placeFinderVersion) {
                Task { await store.nameTracks(with: areas.placeFinder) }
            }
            // Поездку удалили или пришли новые: снимаем выбор, если удалили выбранную, и показываем всё.
            .onChange(of: store.tracks.count) {
                Task { await store.nameTracks(with: areas.placeFinder) }
                if let id = selectedID, !store.tracks.contains(where: { $0.id == id }) {
                    selectedID = nil
                    focusedSegment = nil
                }
                if !store.isBusy {
                    resetCamera()
                    areas.start(tracks: store.tracks)
                }
            }
    }

    // MARK: - Части экрана

    /// Карта, кнопка записи, подпись сверху и панель снизу — и что меняется, когда панель листают.
    private var screen: some View {
        mapLayer
            .overlay { recordButton }
            .safeAreaInset(edge: .top) { topBar }
            .sheet(isPresented: .constant(true)) { panel }
            .task { await store.load() }
            // Кнопка Record встаёт над панелью, только когда панель опущена.
            .onChange(of: panelHeight, initial: true) {
                panelFrame.isSmall = panelHeight == panelSmall
            }
            // Перелистнули панель на другой экран: снимаем выбор поездки и ставим камеру под новый экран.
            // Поездка остаётся, только если перешли в Activities ради неё (из календаря).
            .onChange(of: mode) {
                if gapEdit != nil { finishGapEdit() }
                if partEdit != nil { finishPartEdit() }
                if mode != .activities {
                    selectedID = nil
                    focusedSegment = nil
                    ridesHere = nil
                }
                if selectedID == nil { resetCamera() }
            }
            // В календаре выбрали другой месяц, год или день — камера на его поездки.
            .onChange(of: period) {
                if mode == .calendar && selectedID == nil { camera = overviewCamera }
            }
    }

    /// Карта — отдельный кусок экрана. Она обновляется, только когда меняется то,
    /// что на ней нарисовано, или камера, а не при каждом движении панели.
    private var mapLayer: some View {
        let children = mapChildren    // считаем один раз: у Италии это могут быть тысячи коммун
        return MapLayer(scene: MapScene(tracks: mapTracks,
                                        tracksKey: tracksKey,
                                        selectedID: selectedID,
                                        focusedSegment: focusedSegment,
                                        mode: mode,
                                        focus: mapFocus,
                                        areaChildren: children,
                                        outlines: areas.outlines,
                                        style: areaStyle(children),
                                        areasKey: areasKey(children),
                                        gap: gapEdit,
                                        part: partEdit,
                                        ferries: showFerries,
                                        relief: showRelief,
                                        appearance: appearance,
                                        recording: recorder.isRecording ? recorder.line : nil),
                        camera: camera,
                        panel: mapPanel,
                        onTap: handleTap,
                        onGapGesture: handleGapGesture,
                        onPartGesture: handlePartGesture)
            .equatable()
    }

    /// Правка на карте: восстанавливаешь пропуск или правишь часть поездки.
    private var isEditingOnMap: Bool { gapEdit != nil || partEdit != nil }

    /// Пока правишь на карте — одна низкая высота: карта нужна, чтобы ставить и тащить точки.
    /// Пока пишешь поездку — панель опущена и не поднимается: в ней только цифры записи.
    private var panelDetents: Set<PresentationDetent> {
        if recorder.isRecording { return [panelSmall] }
        return isEditingOnMap ? [panelGap] : [panelSmall, .medium, .large]
    }

    /// Панель одной высоты, которую не тянут: правка на карте или запись.
    private var isPanelFixed: Bool { isEditingOnMap || recorder.isRecording }

    private var mapPanel: MapPanel {
        if panelHeight == panelSmall { return .small }
        if panelHeight == panelGap { return .gapEdit }
        return panelHeight == .large ? .large : .medium
    }

    /// Сверху над картой ничего постоянного нет: компас (его ставит MapLibreView) — только когда карта
    /// повёрнута, шестерёнка — в панели, в шапке Activities. При запуске справа — подпись авторов карты.
    private var topBar: some View {
        HStack {
            Spacer()
            if showCredit {
                mapCredit
                    .transition(.opacity)
            }
        }
        .padding(.trailing, 12)
        .padding(.top, 8)
    }

    /// Record и Stop — на одном месте: над опущенной панелью, той же ширины. Кнопка стоит на месте экрана:
    /// поднимаешь панель — панель наезжает на кнопку и закрывает её. Пока правишь на карте — кнопки нет.
    private var recordButton: some View {
        GeometryReader { geometry in
            if !isEditingOnMap, let panel = panelFrame.resting {
                let screen = geometry.frame(in: .global)
                Group {
                    if recorder.isRecording { stopButton } else { startButton }
                }
                // Ширина панели; если панель во всю ширину экрана — с полями по краям.
                .frame(width: min(panel.width, screen.width - 32))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, max(0, screen.maxY - panel.minY) + 10)
                .offset(x: panel.midX - screen.midX)
            }
        }
        .ignoresSafeArea()
    }

    /// Record — красная. Stop — наоборот: белая с красным, квадрат вместо круга (как в Диктофоне).
    private var startButton: some View {
        Button(action: startRecording) {
            Label("Record", systemImage: "record.circle")
                .font(.headline)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(.red)
    }

    private var stopButton: some View {
        Button(action: stopTapped) {
            Label("Stop", systemImage: "stop.fill")
                .font(.headline)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(.white)
        .overlay { Capsule().strokeBorder(.red, lineWidth: 1.5) }
        .disabled(isSavingRecording)
    }

    /// Авторы карты: по правилам OSMF подпись видна, когда карта появляется, без нажатий,
    /// и может исчезнуть через 5 секунд, если её можно найти потом (Settings → About).
    private var mapCredit: some View {
        Link(destination: URL(string: "https://www.openstreetmap.org/copyright")!) {
            // Без подложки, как подписи на самой карте: тёмный текст с белым ореолом читается на любом фоне.
            Text("OpenFreeMap © OpenMapTiles · © OpenStreetMap contributors")
                .font(.caption2.weight(.medium))
                .foregroundStyle(Color(white: 0.25))
                .shadow(color: .white, radius: 1)
                .shadow(color: .white, radius: 2)
        }
        .task {
            try? await Task.sleep(for: .seconds(5))
            withAnimation(.easeOut(duration: 0.6)) { showCredit = false }
        }
    }

    /// Панель снизу. Обычно — три экрана, которые листаются влево-вправо: Calendar · Activities · Places.
    /// Пока открыта поездка, список «Rides here» или правка на карте — один экран, без перелистывания:
    /// случайный свайп не должен их закрыть.
    private var panel: some View {
        panelContent
            .environment(store)
            .environment(areas)
            // Нажали на карте на нескачанную страну. Вопрос — из панели: поверх открытой панели
            // сама карта ничего показать не может.
            .alert(offeredCountry.map { "Download \($0.name)?" } ?? "",
                   isPresented: Binding(get: { offeredCountry != nil }, set: { if !$0 { offeredCountry = nil } }),
                   presenting: offeredCountry) { country in
                Button("Download") { areas.download(country.code) }
                Button("Cancel", role: .cancel) {}
            } message: { country in
                Text("\(country.municipalities.formatted()) municipalities · "
                     + ByteCountFormatter.string(fromByteCount: Int64(country.size), countStyle: .file))
            }
            // Настройки — на весь экран, без полоски карты сверху (два окна снизу сразу показать нельзя).
            .fullScreenCover(isPresented: $showSettings) {
                SettingsSheet()
                    .environment(store)
            }
            // Плотная панель вместо стекла. По её фону видно, где стоит панель: над опущенной — кнопка Record.
            .presentationBackground {
                Color(uiColor: .systemBackground)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { panelFrame.moved(to: $0) }
            }
            // Карта под панелью нажимается, пока панель не выше половины экрана (а при правке и записи — всегда).
            .presentationDetents(panelDetents, selection: $panelHeight)
            .presentationBackgroundInteraction(isPanelFixed ? .enabled : .enabled(upThrough: .medium))
            .presentationDragIndicator(isPanelFixed ? .hidden : .visible)
            .interactiveDismissDisabled()
    }

    /// Что внутри панели. Вопросы про запись — тоже отсюда: кнопки над панелью их показать не могут,
    /// пока панель открыта поверх карты.
    private var panelContent: some View {
        Group {
            if recorder.isRecording {
                RecordingCard(recorder: recorder, isSaving: isSavingRecording, problem: recordingProblem)
            } else if let gapEdit {
                GapEditCard(edit: gapEdit, progress: gapProgress, onSave: saveGap,
                            onSkip: skipGap,
                            onCancel: finishGapEdit, onUndo: undoGapPoint)
            } else if let partEdit, let track = store.tracks.first(where: { $0.id == partEdit.trackID }) {
                PartEditCard(track: track, part: partEdit, onAction: applyPart, onCancel: finishPartEdit)
            } else if mode == .activities && (selectedID != nil || ridesHere != nil) {
                activitiesPanel
            } else {
                VStack(spacing: 0) {
                    PanelTabs(mode: $mode)
                    TabView(selection: $mode) {
                        // Каждый экран прижат к верху: на низкой панели не влезающее уходит вниз,
                        // за край, а не срезается сверху под вкладками.
                        CalendarPanel(period: $period, onOpenRide: openFromCalendar)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .tag(MapMode.calendar)
                        activitiesPanel
                            .frame(maxHeight: .infinity, alignment: .top)
                            .tag(MapMode.activities)
                        PlacesPanel()
                            .frame(maxHeight: .infinity, alignment: .top)
                            .tag(MapMode.places)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
            }
        }
        // Нажали Record, а геопозиция для приложения выключена.
        .alert("Location is off", isPresented: $locationOff) {
            Button("Open Settings") { RideRecorder.openSettings() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("To record a ride, allow Contado to use your location.")
        }
        // Нажали Stop.
        .confirmationDialog("Stop recording?", isPresented: $askStop, titleVisibility: .visible) {
            Button("Save ride", action: saveRecording)
            Button("Discard", role: .destructive, action: discardRecording)
            Button("Keep recording", role: .cancel) {}
        }
    }

    private var activitiesPanel: some View {
        ActivitiesPanel(selectedID: selectedID, focusedSegment: focusedSegment, ridesHere: ridesHere,
                        gapsOnly: $gapsOnly,
                        onSelect: select, onBack: deselect, onFocus: focus,
                        onRestoreGap: restoreOneGap, onRestoreAllGaps: restoreAllGaps,
                        onEditPart: startPartEdit,
                        onOpenCalendar: openCalendar,
                        onOpenSettings: { showSettings = true },
                        onCloseRidesHere: { ridesHere = nil })
    }

    /// Перелистнуть панель на календарь (с месяцем — сразу на него).
    private func openCalendar(_ month: Date?) {
        if let month { period = CalendarPeriod(scope: .month, anchor: month, day: nil) }
        withAnimation(.snappy) { mode = .calendar }
    }

    /// Поездка из календаря — открыть её в Activities.
    private func openFromCalendar(_ track: Track) {
        mode = .activities
        select(track)
    }

    /// Выбранная область на карте: в Places — открытая область (в списке стран — никакой).
    private var mapFocus: Region? {
        mode == .places ? areas.placeFocus : nil
    }

    /// Части на карте: в Places — части открытой области по выбранной группировке,
    /// в списке стран — сами страны.
    private var mapChildren: [Region] {
        guard mode == .places else { return [] }
        return areas.placeMapParts(of: areas.placeFocus)
    }

    /// Области на карте сейчас: выбранная и её части.
    private var shownAreas: [Region] {
        mapChildren + [mapFocus].compactMap { $0 }
    }

    /// Короткий признак того, что на карте другие области (или их границы поменялись).
    private var shownAreasKey: String {
        let children = mapChildren
        return "\(mode)-\(mapFocus?.id ?? 0)-\(children.count)-\(children.first?.id ?? 0)-\(children.last?.id ?? 0)"
            + "-\(areas.regionsVersion)-\(areas.outlines.count)"
    }

    /// Places: посещённые части — цветом.
    private func areaStyle(_ children: [Region]) -> AreaMapStyle {
        .visited(mode == .places ? areas.visitedIDs(among: children) : [])
    }

    /// Короткий «отпечаток» областей: изменился — значит, карту надо перерисовать.
    private func areasKey(_ children: [Region]) -> String {
        let focusID = mapFocus?.id ?? 0
        let first = children.first?.id ?? 0
        let last = children.last?.id ?? 0
        return "\(focusID)-\(children.count)-\(first)-\(last)-\(areas.outlines.count)-\(areas.visits.count)"
    }

    private var selectedTrack: Track? {
        store.tracks.first { $0.id == selectedID }
    }

    /// Поездки на карте: пока в панели открыт календарь — только выбранного месяца, года или дня, иначе все.
    private var calendarFilter: Bool { mode == .calendar }

    private var mapTracks: [Track] {
        calendarFilter ? store.tracks.filter { period.contains($0.startDate) } : store.tracks
    }

    /// Короткий «отпечаток» списка поездок: изменился — значит, карту надо перерисовать.
    /// restoredVersion — восстановили пропуск или поправили поездку; в календаре — ещё выбранное время.
    private var tracksKey: String {
        let base = "\(store.tracks.count)-\(store.tracks.first?.id ?? "")-\(store.tracks.last?.id ?? "")-\(store.restoredVersion)"
        return calendarFilter ? base + "-cal-" + period.key : base
    }

    /// Обзор в Activities: открыт календарь — все поездки выбранного времени,
    /// иначе — где катаешься чаще всего.
    private var overviewCamera: MapCameraTarget { calendarFilter ? .everything : .home }

    /// В Activities — обзор поездок (или открытая поездка), в Places — открытая область.
    /// Пока идёт запись — ничего: карта следует за тобой.
    private func resetCamera() {
        guard !recorder.isRecording else { return }
        switch mode {
        case .activities, .calendar:
            // Открыта поездка (например, только что записанная) — камера остаётся на ней.
            if mode == .activities, let track = selectedTrack {
                camera = .box(track.box)
            } else {
                camera = overviewCamera
            }
        case .places:
            // Страна — без заморских земель; список стран — все твои страны; стран нет — где катаешься.
            if let box = areas.cameraBox(for: areas.placeFocus) {
                show(box)
            } else {
                camera = .home
            }
        }
    }

    /// Нажали на поездку в списке.
    private func select(_ track: Track) {
        selectedID = track.id
        focusedSegment = nil
        panelHeight = panelSmall                                 // опускаем панель, чтобы не закрывала трек
        camera = .box(track.box)
    }

    /// Нажали на карту. Activities — поездка под пальцем (одна — сразу открываем,
    /// несколько — список «Rides here»). Places — часть области под пальцем.
    private func handleTap(_ tap: MapTap) {
        guard !recorder.isRecording else { return }     // пока пишешь, панель — только карточка записи
        let latitude = tap.coordinate.latitude
        let longitude = tap.coordinate.longitude
        switch mode {
        case .activities:
            // Восстанавливаешь пропуск — нажатие ставит точку, через которую ты проехал.
            if gapEdit != nil {
                addGapPoint(GeoPoint(latitude: latitude, longitude: longitude))
                return
            }
            // Правишь часть поездки — нажатие на поездку выбирает кусок под пальцем, остальное не трогаем.
            if let part = partEdit {
                if let track = store.tracks.first(where: { $0.id == part.trackID }), tap.trackIDs.contains(track.id),
                   let index = segment(of: track, at: tap.coordinate) {
                    let segment = track.analysis.segments[index]
                    partEdit = PartEdit(trackID: track.id, from: segment.startIndex, to: segment.endIndex)
                }
                return
            }
            // Нажали на открытую поездку — выделяем кусок под пальцем, хронология прокручивается к нему,
            // а там — «Edit this part».
            if let track = selectedTrack, tap.trackIDs.contains(track.id),
               let index = segment(of: track, at: tap.coordinate) {
                focusedSegment = index
                if panelHeight == panelSmall { panelHeight = .medium }
                return
            }
            let found = store.tracks.filter { tap.trackIDs.contains($0.id) }
            if found.count == 1, let track = found.first {
                ridesHere = nil
                select(track)
            } else if found.count > 1 {
                selectedID = nil
                focusedSegment = nil
                ridesHere = found.map(\.id)
                if panelHeight == panelSmall { panelHeight = .medium }   // чтобы список было видно
            }
        case .calendar:
            // Поездка под пальцем — открыть её в Activities (несколько — список «Rides here»).
            let found = mapTracks.filter { tap.trackIDs.contains($0.id) }
            guard !found.isEmpty else { return }
            mode = .activities
            if found.count == 1, let track = found.first {
                select(track)
            } else {
                ridesHere = found.map(\.id)
                panelHeight = .medium
            }
        case .places:
            let parts = areas.placeMapParts(of: areas.placeFocus)
            if let part = areas.area(at: latitude, longitude, among: parts) {
                areas.setPlaceFocus(part)
            } else if areas.placeFocus == nil, let country = areas.catalogCountry(at: latitude, longitude) {
                // В списке стран нажали на страну, которой ещё нет на телефоне, — предлагаем её скачать.
                offeredCountry = country
            }
        }
    }

    /// «Назад» из подробностей.
    private func deselect() {
        selectedID = nil
        focusedSegment = nil
        camera = overviewCamera
    }

    /// Нажали на кусок в хронологии. Повторное нажатие — обратно ко всей поездке.
    private func focus(_ index: Int) {
        guard let track = selectedTrack else { return }
        if focusedSegment == index {
            focusedSegment = nil
            camera = .box(track.box)
            return
        }
        focusedSegment = index
        if panelHeight == .large { panelHeight = .medium }      // чтобы карта была видна
        var box = track.box(of: track.analysis.segments[index])
        // Восстановленный пропуск — вместе с путём: он может уходить далеко от прямой.
        if let restored = track.restoration(of: index), let route = GeoBox(around: restored.points) {
            box = box.union(route.padded(fraction: 0.05, meters: 150))
        }
        camera = .box(box)
    }

    // MARK: - Запись поездки

    /// Record: запись начинается сразу. Панель — карточка записи, карта следует за тобой.
    private func startRecording() {
        guard recorder.start() else {
            locationOff = true
            return
        }
        selectedID = nil
        focusedSegment = nil
        ridesHere = nil
        recordingProblem = nil
        mode = .activities
        panelHeight = panelSmall
    }

    /// Stop: спрашиваем, сохранить или выбросить. Записать ничего не успели — просто выбрасываем.
    private func stopTapped() {
        if recorder.line.count < 2 {
            discardRecording()
        } else {
            askStop = true
        }
    }

    /// «Save ride»: запись становится обычной поездкой, как импорт GPX, и сразу открывается.
    private func saveRecording() {
        guard !isSavingRecording else { return }
        isSavingRecording = true
        recordingProblem = nil
        let firstTime = recorder.firstTime
        Task {
            defer { isSavingRecording = false }
            let url: URL
            do {
                guard let file = try await recorder.finish() else {
                    discardRecording()                  // меньше двух точек — сохранять нечего
                    return
                }
                url = file
            } catch {
                recordingProblem = "Couldn't save the ride: \(error.localizedDescription)"
                recorder.resume()
                return
            }
            await store.importFiles([url])
            try? FileManager.default.removeItem(at: url)
            // Поездка — по имени файла; если такая уже была (сохранили, но приложение закрылось раньше,
            // чем запись стёрлась), — по времени начала.
            let track = store.tracks.first { $0.id == url.lastPathComponent }
                ?? store.tracks.first { ride in
                    firstTime.map { abs(ride.startDate.timeIntervalSince($0)) < 1 } ?? false
                }
            guard let track else {
                // Не сохранилось — запись остаётся на телефоне и идёт дальше, Stop можно нажать ещё раз.
                recordingProblem = store.problems.first ?? "Couldn't save the ride."
                recorder.resume()
                return
            }
            recorder.clear()
            panelHeight = panelSmall
            select(track)
        }
    }

    // MARK: - GPX из другого приложения

    /// iOS кладёт копию файла во «входящие» (Documents/Inbox) и открывает Contado. Добавляем её как обычный
    /// импорт, копию из «входящих» стираем; пришла одна новая поездка — сразу её открываем.
    private func openSharedFile(_ url: URL) {
        Task {
            // Приложение только запускается — сначала дочитываем поездки с телефона, иначе новая потеряется.
            while !store.isLoaded || store.isBusy {
                try? await Task.sleep(for: .milliseconds(200))
            }
            let before = Set(store.tracks.map(\.id))
            await store.importFiles([url])
            if url.path(percentEncoded: false).contains("/Documents/Inbox/") {
                try? FileManager.default.removeItem(at: url)
            }
            let added = store.tracks.filter { !before.contains($0.id) }
            guard added.count == 1, let track = added.first, !recorder.isRecording, !isEditingOnMap else { return }
            ridesHere = nil
            mode = .activities
            select(track)
        }
    }

    /// «Discard» — или Stop, когда записать ничего не успели.
    private func discardRecording() {
        recorder.clear()
        recordingProblem = nil
        panelHeight = panelSmall
    }

    // MARK: - Восстановление пропуска

    /// «Restore route» / «Edit route» у одного куска «без GPS».
    private func restoreOneGap(_ index: Int) {
        gapQueue = []
        gapQueueTotal = 0
        startGapEdit(index)
    }

    /// «Restore N GPS gaps»: все невосстановленные пропуски поездки по порядку.
    /// Камера подлетает к каждому, ты сохраняешь, правишь или пропускаешь — и сразу следующий.
    private func restoreAllGaps() {
        guard let track = selectedTrack else { return }
        let todo = track.openGaps
        guard let first = todo.first else { return }
        gapQueue = Array(todo.dropFirst())
        gapQueueTotal = todo.count
        startGapEdit(first)
    }

    /// Следующий пропуск в проходе «все подряд» (после Save или Skip); больше нет — конец.
    private func nextGap() {
        guard !gapQueue.isEmpty else {
            finishGapEdit()
            return
        }
        startGapEdit(gapQueue.removeFirst())
    }

    /// Skip есть только в проходе «все подряд».
    private var skipGap: (() -> Void)? {
        guard gapQueueTotal > 0 else { return nil }
        return { nextGap() }
    }

    /// «2 of 5» — какой по счёту пропуск в проходе «все подряд».
    private var gapProgress: String? {
        guard gapQueueTotal > 0 else { return nil }
        return "\(gapQueueTotal - gapQueue.count) of \(gapQueueTotal)"
    }

    /// Открыть пропуск для правки. Уже восстановленный — как был, новый — сразу просим путь.
    private func startGapEdit(_ index: Int) {
        guard let track = selectedTrack, track.analysis.segments.indices.contains(index) else { return }
        let segment = track.analysis.segments[index]
        guard segment.kind == .gap else { return }
        let first = track.points[segment.startIndex]
        let last = track.points[segment.endIndex]
        var edit = GapEdit(trackID: track.id, segment: index,
                           start: GeoPoint(latitude: first.latitude, longitude: first.longitude),
                           end: GeoPoint(latitude: last.latitude, longitude: last.longitude),
                           startTime: first.time, endTime: last.time,
                           kind: track.analysis.mode == .bike ? .bike : .walk)
        if let old = track.restoration(of: index) {
            // Концы могли быть передвинуты — путь начинается и кончается там, где их оставил.
            edit.start = old.points.first ?? edit.start
            edit.end = old.points.last ?? edit.end
            edit.via = old.via
            edit.route = old.points
            edit.source = old.source
        }
        if panelHeight != panelGap { panelBeforeGap = panelHeight }
        focusedSegment = nil
        gapEdit = edit
        panelHeight = panelGap
        showGap(edit)
        if edit.route.isEmpty { routeGap(fit: true) }
    }

    /// Попросить путь через концы пропуска и твои точки. Ответ на устаревший запрос не берём.
    private func routeGap(fit: Bool = false) {
        guard var edit = gapEdit else { return }
        edit.request += 1
        edit.isRouting = true
        gapEdit = edit
        let request = edit.request
        let stops = edit.stops
        gapRouting?.cancel()
        gapRouting = Task {
            let result = await GapRouter.route(through: stops)
            guard var current = gapEdit, current.request == request else { return }
            current.route = result.points
            current.source = result.source
            current.problem = result.problem
            current.isRouting = false
            gapEdit = current
            if fit { showGap(current) }
        }
    }

    private func addGapPoint(_ point: GeoPoint) {
        guard var edit = gapEdit else { return }
        edit.history.append(edit.stops)
        edit.via = GapRouter.insert(point, into: edit.via, from: edit.start, to: edit.end)
        gapEdit = edit
        routeGap()
    }

    private func undoGapPoint() {
        guard var edit = gapEdit, let previous = edit.history.popLast() else { return }
        edit.restore(previous)
        gapEdit = edit
        routeGap()
    }

    /// Точки на карте: убрать нажатием, передвинуть или вставить на путь перетаскиванием.
    private func handleGapGesture(_ gesture: GapGesture) {
        guard var edit = gapEdit else { return }
        let before = edit.stops
        switch gesture {
        case .remove(let index):
            guard edit.via.indices.contains(index) else { return }
            edit.via.remove(at: index)
        case .move(let index, let point):
            guard edit.via.indices.contains(index) else { return }
            edit.via[index] = point
        case .insert(let index, let point):
            edit.via.insert(point, at: min(max(index, 0), edit.via.count))
        case .moveStart(let point):
            edit.start = point
        case .moveEnd(let point):
            edit.end = point
        }
        edit.history.append(before)
        gapEdit = edit
        routeGap()
    }

    private func saveGap() {
        guard let edit = gapEdit, !edit.isRouting, edit.route.count >= 2,
              let track = store.tracks.first(where: { $0.id == edit.trackID }) else { return }
        store.saveRestoration(edit.restored, for: track)
        if gapQueueTotal > 0 {
            nextGap()
        } else {
            finishGapEdit()
        }
    }

    /// Закончить правку (Save, Cancel, Stop или смена режима): панель — на прежнюю высоту.
    private func finishGapEdit() {
        gapRouting?.cancel()
        gapRouting = nil
        gapEdit = nil
        gapQueue = []
        gapQueueTotal = 0
        panelHeight = panelBeforeGap
    }

    /// Камера — на весь пропуск: концы, твои точки и путь.
    private func showGap(_ edit: GapEdit) {
        guard let box = GeoBox(around: [edit.start, edit.end] + edit.via + edit.route) else { return }
        camera = .box(box.padded(fraction: 0.1, meters: 150))
    }

    // MARK: - Правка части поездки

    /// «Edit this part» у куска или «Edit part of the ride» в меню (nil — часть в середине поездки).
    private func startPartEdit(_ segment: Int?) {
        guard let track = selectedTrack, track.points.count >= 2 else { return }
        let count = track.points.count
        var from: Int
        var to: Int
        if let segment, track.analysis.segments.indices.contains(segment) {
            from = track.analysis.segments[segment].startIndex
            to = track.analysis.segments[segment].endIndex
        } else {
            let middle = count / 2, span = max(1, count / 20)
            from = max(0, middle - span)
            to = min(count - 1, middle + span)
        }
        if to <= from {
            to = min(count - 1, from + 1)
            from = max(0, to - 1)
        }
        if panelHeight != panelGap { panelBeforeGap = panelHeight }
        focusedSegment = nil
        partEdit = PartEdit(trackID: track.id, from: from, to: to)
        panelHeight = panelGap
        if let box = GeoBox(around: track.points[from...to]) {
            camera = .box(box.padded(fraction: 0.15, meters: 150))
        }
    }

    /// Перетащили оранжевую ручку: начало всегда раньше конца.
    private func handlePartGesture(_ gesture: PartGesture) {
        guard var part = partEdit else { return }
        switch gesture {
        case .from(let index): part.from = max(0, min(index, part.to - 1))
        case .to(let index): part.to = max(index, part.from + 1)
        }
        partEdit = part
    }

    /// Применить правку к выбранной части. Поездка собирается заново; после «Bad GPS» —
    /// сразу восстановление пути через получившийся пропуск.
    private func applyPart(_ action: PartAction) {
        guard let part = partEdit, let track = store.tracks.first(where: { $0.id == part.trackID }),
              track.points.indices.contains(part.from), track.points.indices.contains(part.to) else { return }
        let from = track.points[part.from].time
        let to = track.points[part.to].time
        let atStart = part.from == 0
        let atEnd = part.to == track.points.count - 1
        var edits = track.edits
        switch action {
        case .kind(let kind):
            edits.kinds.append(KindChange(from: from, to: to, kind: kind))
        case .badGPS:
            guard !atStart, !atEnd else { return }
            edits.bad.append(TimeSpan(from: from, to: to))
        case .trim:
            guard atStart != atEnd else { return }
            if atStart { edits.start = to } else { edits.end = from }
        }
        finishPartEdit()
        Task {
            await store.setEdits(edits, for: track.id)
            guard case .badGPS = action, let updated = selectedTrack else { return }
            let gap = updated.gapIndices.first { index in
                let segment = updated.analysis.segments[index]
                return abs(updated.points[segment.startIndex].time.timeIntervalSince(from)) < 1
            }
            if let gap { restoreOneGap(gap) }
        }
    }

    private func finishPartEdit() {
        partEdit = nil
        panelHeight = panelBeforeGap
    }

    /// Кусок поездки под точкой карты: ближайший шаг трека (отрезок между соседними точками),
    /// а для восстановленного пропуска — его путь.
    private func segment(of track: Track, at coordinate: CLLocationCoordinate2D) -> Int? {
        let points = track.points
        guard points.count >= 2 else { return nil }
        // Плоские координаты: долгота сжата по широте, на масштабе нажатия Земля почти плоская.
        let scale = cos(coordinate.latitude * .pi / 180)
        func flat(_ latitude: Double, _ longitude: Double) -> (x: Double, y: Double) {
            ((longitude - coordinate.longitude) * scale, latitude - coordinate.latitude)
        }
        var bestStep = 0
        var bestDistance = Double.infinity
        for k in 0..<(points.count - 1) {
            let a = flat(points[k].latitude, points[k].longitude)
            let b = flat(points[k + 1].latitude, points[k + 1].longitude)
            let dx = b.x - a.x, dy = b.y - a.y
            let length2 = dx * dx + dy * dy
            let t = length2 > 0 ? max(0, min(1, -(a.x * dx + a.y * dy) / length2)) : 0
            let x = a.x + t * dx, y = a.y + t * dy
            let distance = x * x + y * y
            if distance < bestDistance {
                bestDistance = distance
                bestStep = k
            }
        }
        var best = track.analysis.segments.firstIndex { $0.startIndex <= bestStep && bestStep < $0.endIndex }
        for index in track.gapIndices {
            guard let restored = track.restoration(of: index) else { continue }
            for point in restored.points {
                let p = flat(point.latitude, point.longitude)
                let distance = p.x * p.x + p.y * p.y
                if distance < bestDistance {
                    bestDistance = distance
                    best = index
                }
            }
        }
        return best
    }

    /// Подлёт к рамке области. Место под панель карта оставит сама.
    private func show(_ box: GeoBox?) {
        guard let box else { return }
        camera = .box(box)
    }
}

/// Карта. Equatable: SwiftUI сравнивает новую и старую версию через ==
/// и не трогает карту, если нарисованное и камера не изменились (например, просто сдвинули панель).
private struct MapLayer: View, Equatable {
    let scene: MapScene
    let camera: MapCameraTarget
    let panel: MapPanel
    let onTap: (MapTap) -> Void
    let onGapGesture: (GapGesture) -> Void
    let onPartGesture: (PartGesture) -> Void

    /// Сравниваем только короткие признаки, а не тысячи точек.
    static func == (a: MapLayer, b: MapLayer) -> Bool {
        a.scene.looksSame(as: b.scene) && a.camera.id == b.camera.id
    }

    var body: some View {
        MapLibreView(scene: scene, camera: camera, panel: panel, onTap: onTap,
                     onGapGesture: onGapGesture, onPartGesture: onPartGesture)
            .ignoresSafeArea()
    }
}

/// Где стоит опущенная панель (в координатах экрана): над ней — кнопка Record.
/// Запоминаем место, когда панель остановилась внизу. Пока её тянут пальцем, место не меняется:
/// кнопка стоит, панель наезжает на неё.
@MainActor
@Observable
private final class PanelFrame {
    private(set) var resting: CGRect?
    @ObservationIgnored var isSmall = true
    @ObservationIgnored private var settle: Task<Void, Never>?

    func moved(to frame: CGRect) {
        settle?.cancel()
        settle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled, self.isSmall, frame.width > 0 else { return }
            // Панель держат пальцем выше обычного (замерла посреди движения) — это не её место.
            if let resting = self.resting, frame.height > resting.height + 40 { return }
            if self.resting != frame { self.resting = frame }
        }
    }
}

/// Вкладки панели над её экранами — они же заголовок: активный экран крупно.
/// Три равные колонки: Calendar прижат влево, Activities — точно по центру, Places — вправо.
/// Нажатие — перейти; панель ещё листается свайпом влево-вправо.
private struct PanelTabs: View {
    @Binding var mode: MapMode

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            tab(.calendar, alignment: .leading)
            tab(.activities, alignment: .center)
            tab(.places, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 10)       // воздух между заголовком и содержимым экрана
    }

    private func tab(_ item: MapMode, alignment: Alignment) -> some View {
        Button {
            withAnimation(.snappy) { mode = item }
        } label: {
            Text(item.title)
                .font(item == mode ? .title2.bold() : .subheadline)
                .foregroundStyle(item == mode ? Color.primary : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: alignment)
    }
}

/// Экраны панели (и что показывает карта): календарь, все поездки, места, где был.
enum MapMode: CaseIterable, Identifiable {
    case calendar, activities, places

    var id: Self { self }

    var title: String {
        switch self {
        case .calendar: return "Calendar"
        case .activities: return "Activities"
        case .places: return "Places"
        }
    }
}

#Preview {
    ContentView()
}
