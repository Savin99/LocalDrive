import SwiftUI

// Черновик карточки из чата: «запомни: у Камилы домофон 45, этаж 3» или
// скриншот, разобранный облаком. Как и с файлами, чат только предлагает: в
// «Карточки» черновик попадает по «Сохранить». Карточка с тем же id уже есть —
// это правка, «Сохранить» её обновит. Под карточкой — тихая строка действий,
// а не тяжёлые кнопки: сама карточка важнее
struct FactProposalCardView: View {
    let draft: FactCard

    @Environment(FactStore.self) private var facts
    @Environment(\.chatActions) private var actions
    @State private var editing = false
    @State private var edited: FactCard?
    @State private var saveTick = 0

    private var current: FactCard { edited ?? draft }
    private var existing: FactCard? { facts.card(id: draft.id) }

    /// Сохранено, если в «Карточках» лежит ровно это — вместе с оформлением:
    /// другой цвет или вид из правки — повод сохранить ещё раз
    private var isSaved: Bool {
        guard let existing else { return false }
        return existing.title == current.title
            && existing.subtitle == current.subtitle
            && existing.items == current.items
            && existing.symbol == current.symbol
            && existing.color == current.color
            && existing.style == current.style
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FactCardView(card: current)
            actionBar
                .padding(.horizontal, 4)
                .animation(.snappy(duration: 0.25), value: isSaved)
        }
        .sensoryFeedback(.success, trigger: saveTick)
        .sheet(isPresented: $editing) {
            FactEditorView(card: current) { updated in
                edited = updated
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chatCard-factProposal")
    }

    @ViewBuilder
    private var actionBar: some View {
        if isSaved {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Theme.color(current.color))
                Text("Сохранено в «Карточках»")
                    .foregroundStyle(Theme.ink.opacity(0.75))
            }
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 36)
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("factSaved")
        } else {
            // Колонка ответа в чате уже экрана: кнопки не сжимаются до «Сохран…»,
            // а с крупным шрифтом встают одна под другой
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    saveButton
                    editButton
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 8) {
                    saveButton
                    editButton
                }
            }
            .transition(.opacity)
        }
    }

    private var saveButton: some View {
        Button {
            if existing == nil { facts.add(current) } else { facts.update(current) }
            actions.reportDecision("Действие пользователя: сохранил карточку «\(current.title)»", "fact_saved")
            saveTick &+= 1
        } label: {
            Label(existing == nil ? "Сохранить" : "Обновить", systemImage: existing == nil ? "plus" : "arrow.triangle.2.circlepath")
                .font(.subheadline.weight(.semibold))
                .fixedSize()
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(minHeight: 36)
                .primaryCapsule()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("factSave")
    }

    private var editButton: some View {
        Button {
            editing = true
        } label: {
            Label("Изменить", systemImage: "pencil")
                .font(.subheadline.weight(.semibold))
                .fixedSize()
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(minHeight: 36)
                .secondaryCapsule()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("factEdit")
    }
}
