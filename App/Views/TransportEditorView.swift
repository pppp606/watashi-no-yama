import SeriesShared
import SwiftUI
import WatashiCore
import WatashiUI

/// 帰りのバス停・駅と発車時刻の手動登録
struct TransportEditorView: View {
    @State var stop: TransportStop
    let onSave: (TransportStop) -> Void
    let onCancel: () -> Void
    @State private var newTime = Calendar.current.date(bySettingHour: 15, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var newDays: Set<ServiceDayType> = Set(ServiceDayType.allCases)
    @State private var newReservation = false
    @State private var bulkText = ""
    @State private var hasValidity = false

    init(stop: TransportStop, onSave: @escaping (TransportStop) -> Void, onCancel: @escaping () -> Void) {
        _stop = State(initialValue: stop)
        self.onSave = onSave
        self.onCancel = onCancel
        _hasValidity = State(initialValue: stop.validUntil != nil)
    }

    @State private var keyboard = KeyboardState()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("バス停・駅", text: $stop.name)
                    TextField("事業者", text: Binding(get: { stop.operatorName ?? "" }, set: { stop.operatorName = $0.isEmpty ? nil : $0 }))
                    TextField("路線", text: Binding(get: { stop.lineName ?? "" }, set: { stop.lineName = $0.isEmpty ? nil : $0 }))
                    WStepper("準備 \(Int(stop.boardingBufferMinutes))分", value: Binding(get: { Int(stop.boardingBufferMinutes) }, set: { stop.boardingBufferMinutes = Double($0) }), in: 0...60)
                    WStepper("徒歩 \(Int(stop.extraWalkMinutes))分", value: Binding(get: { Int(stop.extraWalkMinutes) }, set: { stop.extraWalkMinutes = Double($0) }), in: 0...120)
                }
                Section {
                    ForEach(stop.departures.sorted { $0.minuteOfDay < $1.minuteOfDay }) { d in
                        HStack {
                            Text(d.timeLabel).font(.body.monospacedDigit().weight(.semibold))
                            Text(ServiceDayType.allCases.filter { d.serviceDays.contains($0) }.map(\.label).joined(separator: "・")).font(.footnote)
                            if d.reservationRequired { Text("予約制").font(.footnote).underline() }
                            if d.seasonStart != nil { Text("季節運行").font(.footnote) }
                        }
                    }
                    .onDelete { idx in
                        let sorted = stop.departures.sorted { $0.minuteOfDay < $1.minuteOfDay }
                        let ids = Set(idx.map { sorted[$0].id })
                        SeriesLog.tap("transport.departure.delete", ["count": .int(ids.count)])
                        stop.departures.removeAll { ids.contains($0.id) }
                    }
                } header: { Text("\(stop.departures.count)便") }
                Section {
                    DatePicker("時刻", selection: $newTime, displayedComponents: .hourAndMinute)
                    ForEach(ServiceDayType.allCases, id: \.self) { t in
                        Toggle(t.label, isOn: Binding(get: { newDays.contains(t) }, set: { if $0 { newDays.insert(t) } else { newDays.remove(t) } }))
                    }
                    Toggle("予約制", isOn: $newReservation)
                    Button("追加") {
                        let c = Calendar.current.dateComponents([.hour, .minute], from: newTime)
                        stop.departures.append(TransportDeparture(minuteOfDay: (c.hour ?? 0) * 60 + (c.minute ?? 0), serviceDays: newDays, reservationRequired: newReservation))
                        SeriesLog.tap("transport.departure.add")
                    }
                    .disabled(newDays.isEmpty)
                }
                Section {
                    TextField("14:30 15:30 …", text: $bulkText, axis: .vertical)
                    Button("一括追加") {
                        let before = stop.departures.count
                        defer { SeriesLog.tap("transport.departure.bulkAdd", ["count": .int(stop.departures.count - before)]) }
                        for token in bulkText.split(whereSeparator: { " ,、\n".contains($0) }) {
                            let p = token.split(separator: ":")
                            if p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0...29).contains(h), (0...59).contains(m) {
                                stop.departures.append(TransportDeparture(minuteOfDay: h * 60 + m, serviceDays: newDays, reservationRequired: newReservation))
                            }
                        }
                        bulkText = ""
                    }
                }
            }
            .navigationTitle("帰りの便")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if !hasValidity { stop.validUntil = nil }
                        stop.provenance = Provenance(source: "手入力", fetchedAt: Date(), verification: .userProvided)
                        onSave(stop)
                    }
                    .disabled(stop.name.isEmpty)
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .keyboardDismissButton(keyboard)
        .tint(WColor.ink)
    }
}
