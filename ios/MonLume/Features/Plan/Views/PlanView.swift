import SwiftUI

struct PlanView: View {
    @Environment(AppStore.self) private var store
    @State private var showSettings = false

    var body: some View {
        FPScroll {
            roadmapCard
            cashFlowCard
            goalsCard
            tools
        }
        .navigationTitle("Plan")
        .toolbar { OverflowMenu(showSettings: $showSettings) }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    // MARK: Debt-free roadmap

    private var roadmapCard: some View {
        let d = store.data
        let exposure = store.exposure
        let with = Calculators.funding(cash: d.totalCash, exposure: exposure, plan: d.plan, includeBonus: true)
        let without = Calculators.funding(cash: d.totalCash, exposure: exposure, plan: d.plan, includeBonus: false)
        let current = d.plan.includeBonus ? with : without
        let coverage = exposure.paise > 0 ? max(0, min(Double(current.projectedFunds.paise) / Double(exposure.paise), 1)) : 1
        return NavigationLink { RoadmapView() } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Debt-free roadmap", systemImage: "flag.checkered").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                }
                if exposure.paise == 0 {
                    Text("No card exposure to plan around.").font(.footnote).foregroundStyle(Theme.secondaryText)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { scenario("With bonus", with); scenario("Without bonus", without) }
                        VStack(spacing: 12) { scenario("With bonus", with); scenario("Without bonus", without) }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: coverage).tint(Theme.accent)
                        Text("Projected funds cover \(MoneyFormat.percent(coverage * 100, digits: 0)) of card exposure (\(d.plan.includeBonus ? "bonus included" : "bonus excluded")).")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Text("Simplified \(d.plan.months)-month projection. Ignores future interest, fees and timing. Not a payoff date or a guarantee.")
                        .font(.caption2).foregroundStyle(Theme.secondaryText)
                }
            }
            .fpCard(padding: 20)
        }
        .buttonStyle(.plain)
    }

    private func scenario(_ title: String, _ f: Calculators.Funding) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(Theme.secondaryText)
            MoneyText(money: f.isShortfall ? -f.difference : f.difference, style: .abbreviated)
                .font(.system(.title3, design: .rounded).weight(.bold))
            Label(f.isShortfall ? "Shortfall" : "Surplus", systemImage: f.isShortfall ? "arrow.down.right" : "arrow.up.right")
                .font(.caption.weight(.semibold)).foregroundStyle(f.isShortfall ? Theme.negative : Theme.positive)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Cash flow

    private var cashFlowCard: some View {
        let p = store.data.plan
        let surplus = p.monthlyNetSalary - p.monthlyNonCardExpenses
        let spentShare = p.monthlyNetSalary.paise > 0
            ? max(0, min(Double(p.monthlyNonCardExpenses.paise) / Double(p.monthlyNetSalary.paise), 1)) : 0
        return VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "Monthly cash flow")
            VStack(alignment: .leading, spacing: 12) {
                if p.monthlyNetSalary.paise == 0 {
                    Text("Add your income and expenses in the roadmap to see monthly cash flow.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                } else {
                    flowRow("Net salary", p.monthlyNetSalary, symbol: "arrow.down.circle")
                    flowRow("Non-card expenses", -p.monthlyNonCardExpenses, symbol: "arrow.up.circle")
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.accent.opacity(0.25))
                            Capsule().fill(Theme.accent).frame(width: max(8, g.size.width * spentShare))
                        }
                    }
                    .frame(height: 8).accessibilityHidden(true)
                    Divider().overlay(Theme.stroke)
                    flowRow("Left for card payments", surplus, symbol: "equal.circle", bold: true)
                    Text("Before scheduled card payments. Expenses are your own estimate.")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            .fpCard()
        }
    }

    private func flowRow(_ title: String, _ m: Money, symbol: String, bold: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 24).foregroundStyle(Theme.accent).accessibilityHidden(true)
            Text(title).font(.subheadline.weight(bold ? .bold : .regular))
            Spacer(minLength: 8)
            MoneyText(money: m).font(.subheadline.weight(.semibold))
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Goals

    private var goalsCard: some View {
        let goals = store.data.goals
        return VStack(alignment: .leading, spacing: 12) {
            NavigationLink { GoalsView() } label: {
                HStack {
                    Text("Goals").font(.title3.weight(.semibold))
                    Spacer()
                    Text(goals.isEmpty ? "Add" : "Manage").font(.footnote).foregroundStyle(Theme.secondaryText)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                }
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 16) {
                if goals.isEmpty {
                    Text("No goals yet. Add an emergency fund or a purchase goal.").font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                ForEach(goals.prefix(3)) { g in
                    let pct = g.target.paise > 0 ? max(0, min(Double(g.allocated.paise) / Double(g.target.paise), 1)) : 0
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(g.title).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(MoneyFormat.percent(pct * 100, digits: 0)).font(.subheadline.weight(.semibold)).monospacedDigit()
                        }
                        ProgressView(value: pct).tint(Theme.accent)
                        Text("\(store.display(g.allocated, .abbreviated)) of \(store.display(g.target, .abbreviated))" + (g.targetDate.map { " · by \($0.short)" } ?? ""))
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .fpCard()
        }
    }

    // MARK: Tools

    private var tools: some View {
        let emiTotal = store.data.emiPlans.compactMap { Calculators.analyse($0)?.remainingScheduledPayments }.total()
        let dueCount = store.data.cards.filter { $0.dueDate != nil && $0.remainingBilled.paise > 0 }.count
        return VStack(alignment: .leading, spacing: 12) {
            FPSectionHeader(title: "Tools")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) {
                NavigationLink { EMIListView() } label: {
                    tool("EMI optimiser", "arrow.triangle.2.circlepath",
                         store.data.emiPlans.isEmpty ? "No plans" : "\(store.data.emiPlans.count) plans · \(store.display(emiTotal, .abbreviated)) left")
                }
                NavigationLink { PurchaseSimulatorView() } label: { tool("Purchase simulator", "cart", "Cash vs EMI") }
                NavigationLink { CalendarView() } label: { tool("Payment calendar", "calendar.badge.clock", dueCount == 0 ? "Nothing due" : "\(dueCount) due") }
            }
            .buttonStyle(.plain)
        }
    }

    private func tool(_ title: String, _ symbol: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Theme.accent).accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
            Text(subtitle).font(.caption).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fpCard()
        .accessibilityElement(children: .combine)
    }
}

// MARK: Roadmap

struct RoadmapView: View {
    @Environment(AppStore.self) private var store
    @State private var plan: PlanAssumptions = DemoSeed.make().plan
    @State private var salary: Double?
    @State private var expenses: Double?
    @State private var reserve: Double?
    @State private var bonus: Double?

    private var live: PlanAssumptions {
        var p = plan
        p.monthlyNetSalary = .fromDouble(salary ?? 0); p.monthlyNonCardExpenses = .fromDouble(expenses ?? 0)
        p.cashReserve = .fromDouble(reserve ?? 0); p.oneTimeBonus = .fromDouble(bonus ?? 0)
        return p
    }

    var body: some View {
        let p = live
        let exposure = store.exposure
        let with = Calculators.funding(cash: store.data.totalCash, exposure: exposure, plan: p, includeBonus: true)
        let without = Calculators.funding(cash: store.data.totalCash, exposure: exposure, plan: p, includeBonus: false)
        let current = p.includeBonus ? with : without
        return Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(current.isShortfall ? "Projected shortfall" : "Projected surplus").font(.subheadline).foregroundStyle(.secondary)
                    MoneyText(money: current.isShortfall ? -current.difference : current.difference)
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .foregroundStyle(current.isShortfall ? Theme.negative : Theme.positive)
                    Text("Funds \(store.display(current.projectedFunds, .abbreviated)) over \(p.months) months vs card exposure \(store.display(exposure, .abbreviated)).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Label("Simplified projection. Ignores further interest, fees and timing. It is not a verified payoff date.", systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Compare") {
                MetricRow(title: "With bonus", money: with.difference, detail: with.isShortfall ? "Shortfall" : "Surplus")
                MetricRow(title: "Without bonus", money: without.difference, detail: without.isShortfall ? "Shortfall" : "Surplus")
            }
            Section("Assumptions") {
                MoneyField(title: "Monthly net salary", rupees: $salary)
                MoneyField(title: "Monthly non-card expenses", rupees: $expenses)
                MoneyField(title: "Cash reserve to protect", rupees: $reserve)
                MoneyField(title: "One-time net bonus", rupees: $bonus)
                Toggle("Include bonus", isOn: $plan.includeBonus)
                Stepper("Months: \(plan.months)", value: $plan.months, in: 1...24)
                LabeledContent("Cash today") { MoneyText(money: store.data.totalCash) }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.canvas)
        .navigationTitle("Debt-free roadmap").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            plan = store.data.plan
            salary = plan.monthlyNetSalary.rupees; expenses = plan.monthlyNonCardExpenses.rupees
            reserve = plan.cashReserve.rupees; bonus = plan.oneTimeBonus.rupees
        }
        .onChange(of: salary) { _, _ in store.updatePlan(live) }
        .onChange(of: expenses) { _, _ in store.updatePlan(live) }
        .onChange(of: reserve) { _, _ in store.updatePlan(live) }
        .onChange(of: bonus) { _, _ in store.updatePlan(live) }
        .onChange(of: plan.includeBonus) { _, _ in store.updatePlan(live) }
        .onChange(of: plan.months) { _, _ in store.updatePlan(live) }
    }
}

// MARK: EMI

struct EMIListView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        List {
            if store.data.emiPlans.isEmpty {
                ContentUnavailableView("No EMI plans", systemImage: "arrow.triangle.2.circlepath", description: Text("EMI plans appear here once added or imported."))
            }
            ForEach(store.data.emiPlans) { p in
                NavigationLink { EMIDetailView(planID: p.id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text(p.name).font(.headline); Spacer(); MoneyText(money: p.remainingPrincipal).fontWeight(.semibold) }
                        Text("\(store.card(p.cardID)?.name ?? "Card") · \(MoneyFormat.percent(p.annualRatePercent, digits: 1)) a year · \(p.monthsRemaining) months left")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section { DemoBanner() }
        }
        .readableWidth()
        .navigationTitle("EMI optimiser").navigationBarTitleDisplayMode(.inline)
    }
}

struct EMIDetailView: View {
    @Environment(AppStore.self) private var store
    let planID: String
    @State private var quote: Double?
    @State private var showSchedule = false

    var body: some View {
        if let p = store.data.emiPlans.first(where: { $0.id == planID }) {
            let a = Calculators.analyse(p)
            Form {
                Section {
                    LabeledContent("Remaining principal") { MoneyText(money: p.remainingPrincipal) }
                    LabeledContent("Rate", value: "\(MoneyFormat.percent(p.annualRatePercent, digits: 1)) a year")
                    LabeledContent("Months left", value: "\(p.monthsRemaining)")
                    HStack { Text("Status"); Spacer(); ProvenanceTag(provenance: p.provenance) }
                }
                if let a {
                    Section("Remaining scheduled") {
                        MetricRow(title: "Monthly instalment", money: a.monthlyPayment)
                        MetricRow(title: "All remaining payments", money: a.remainingScheduledPayments)
                        MetricRow(title: "Interest still to pay", money: a.remainingInterest)
                    }
                    Section("Closure quote") {
                        MoneyField(title: "Lender's all-in quote", rupees: $quote)
                        if let s = a.estimatedSaving {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(s.isNegative ? "Closing costs more" : "Estimated saving").font(.subheadline).foregroundStyle(.secondary)
                                MoneyText(money: s.isNegative ? -s : s).font(.title.bold())
                                    .foregroundStyle(s.isNegative ? Theme.negative : Theme.positive)
                            }
                        } else {
                            Text("Enter the lender's quote (including taxes and fees) to compare. MonLume doesn't guess one.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Text("This is a comparison only. MonLume doesn't contact your lender or close anything.").font(.footnote).foregroundStyle(.secondary)
                    }
                    Section {
                        Button("View amortisation schedule") { showSchedule = true }
                    }
                } else {
                    Text("Inputs are invalid, so no schedule can be calculated.").foregroundStyle(Theme.negative)
                }
            }
            .navigationTitle(p.name).navigationBarTitleDisplayMode(.inline)
            .onAppear { quote = p.closureQuote?.rupees }
            .onChange(of: quote) { _, v in
                store.setClosureQuote(planID: p.id, quote: (v ?? 0) > 0 ? .fromDouble(v!) : nil)
            }
            .sheet(isPresented: $showSchedule) { ScheduleSheet(plan: p) }
        }
    }
}

struct ScheduleSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let plan: EMIPlan
    var body: some View {
        NavigationStack {
            List(Calculators.amortization(principal: plan.remainingPrincipal.rupees, annualRatePercent: plan.annualRatePercent, months: plan.monthsRemaining)) { r in
                HStack {
                    Text("Month \(r.month)").frame(width: 80, alignment: .leading)
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text("Principal \(store.display(r.principal))")
                        Text("Interest \(store.display(r.interest))").foregroundStyle(.secondary)
                    }.font(.caption).monospacedDigit()
                }
            }
            .navigationTitle("Schedule").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                Text("Illustrative, from the stated rate and months. The lender's schedule takes precedence.")
                    .font(.footnote).foregroundStyle(.secondary).padding().background(.bar)
            }
        }
    }
}

// MARK: Purchase simulator

struct PurchaseSimulatorView: View {
    @Environment(AppStore.self) private var store
    @State private var price: Double? = 150_000
    @State private var rate: Double? = 16
    @State private var months = 12
    @State private var fee: Double? = 1
    @State private var gst: Double? = 18
    @State private var discount: Double? = 3
    @State private var subRate: Double? = 0

    var body: some View {
        let opts = Calculators.purchaseOptions(price: .fromDouble(price ?? 0), annualRatePercent: rate ?? 0, months: months,
                                               feePercent: fee ?? 0, gstPercent: gst ?? 0, cashDiscountPercent: discount ?? 0,
                                               subsidisedRatePercent: subRate ?? 0)
        let cheapest = opts.min { $0.totalCost < $1.totalCost }
        Form {
            Section("Compare") {
                ForEach(opts) { o in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(o.title).font(.headline)
                            if o.id == cheapest?.id { Text("Lowest total").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2).background(Theme.accent.opacity(0.15), in: Capsule()).foregroundStyle(Theme.accent) }
                        }
                        MetricRow(title: "All-in cost", money: o.totalCost)
                        if let m = o.monthly { MetricRow(title: "Monthly", money: m, detail: "for \(o.months) months") }
                        else { MetricRow(title: "Cash needed today", money: o.upfront, detail: "Reduces cash by this amount") }
                    }
                }
                Text("Cash today: \(store.prefs.hideBalances ? "hidden" : MoneyFormat.fullString(store.data.totalCash)). MonLume never borrows or buys for you.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Inputs") {
                MoneyField(title: "Price", rupees: $price)
                Stepper("Tenure: \(months) months", value: $months, in: 3...48, step: 3)
                MoneyField(title: "EMI rate (% a year)", rupees: $rate)
                MoneyField(title: "Processing fee (%)", rupees: $fee)
                MoneyField(title: "GST on interest and fee (%)", rupees: $gst)
                MoneyField(title: "Upfront cash discount (%)", rupees: $discount)
                MoneyField(title: "Subsidised EMI rate (% a year)", rupees: $subRate)
                Text("Merchant subsidy is modelled only as the lower rate you enter. Check it against the real offer.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Purchase simulator").navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Goals & calendar

struct GoalsView: View {
    @Environment(AppStore.self) private var store
    @State private var editing: Goal?

    var body: some View {
        List {
            if store.data.goals.isEmpty {
                ContentUnavailableView("No goals", systemImage: "target", description: Text("Add an emergency fund or a purchase goal."))
            }
            ForEach(store.data.goals) { g in
                Button { editing = g } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack { Text(g.title).font(.headline); Spacer(); MoneyText(money: g.target) }
                        ProgressView(value: min(g.allocated.rupees, g.target.rupees), total: max(g.target.rupees, 1))
                        Text("Allocated \(store.prefs.hideBalances ? "hidden" : MoneyFormat.fullString(g.allocated))" + (g.targetDate.map { " · by \($0.short)" } ?? ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
            }
        }
        .readableWidth()
        .navigationTitle("Goals").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { editing = Goal(id: UUID().uuidString, title: "", target: .zero, allocated: .zero, targetDate: nil) } label: { Label("Add goal", systemImage: "plus") }
            }
        }
        .sheet(item: $editing) { GoalSheet(goal: $0) }
    }
}

struct GoalSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let goal: Goal
    @State private var title = ""
    @State private var target: Double?
    @State private var allocated: Double?
    @State private var date = Date()
    @State private var hasDate = true

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $title)
                MoneyField(title: "Target", rupees: $target)
                MoneyField(title: "Allocated", rupees: $allocated)
                Toggle("Target date", isOn: $hasDate)
                if hasDate { DatePicker("Date", selection: $date, displayedComponents: .date) }
                Text("Allocate each rupee to one goal only, so progress isn't double counted.").font(.footnote).foregroundStyle(.secondary)
            }
            .onAppear { title = goal.title; target = goal.target.rupees; allocated = goal.allocated.rupees; date = goal.targetDate ?? Date(); hasDate = goal.targetDate != nil }
            .navigationTitle("Goal").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var g = goal; g.title = title; g.target = .fromDouble(max(target ?? 0, 0)); g.allocated = .fromDouble(max(allocated ?? 0, 0))
                        g.targetDate = hasDate ? date : nil
                        store.updateGoal(g); dismiss()
                    }.disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct CalendarView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        let dues = store.data.cards.filter { $0.dueDate != nil && $0.remainingBilled.paise > 0 }.sorted { $0.dueDate! < $1.dueDate! }
        List {
            if dues.isEmpty {
                ContentUnavailableView("Nothing due", systemImage: "calendar", description: Text("Cards with a billed balance and due date appear here."))
            }
            ForEach(dues) { c in
                NavigationLink { CardDetailView(cardID: c.id) } label: {
                    LabeledContent {
                        MoneyText(money: c.remainingBilled).fontWeight(.semibold)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.name)
                            Text(c.dueDate! < store.data.asOf ? "Overdue since \(c.dueDate!.short)" : "Due \(c.dueDate!.short)")
                                .font(.caption).foregroundStyle(c.dueDate! < store.data.asOf ? Theme.negative : .secondary)
                        }
                    }
                }
            }
            Section { Text("Full amount due shown. Minimum due isn't tracked yet. Reminders aren't built yet.").font(.footnote).foregroundStyle(.secondary) }
        }
        .readableWidth()
        .navigationTitle("Payment calendar").navigationBarTitleDisplayMode(.inline)
    }
}
