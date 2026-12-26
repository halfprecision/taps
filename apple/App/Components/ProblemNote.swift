import SwiftUI
import TapsCore

struct ProblemNote: View {
    let problem: ConnectionProblem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(problem.title)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
            Text(problem.advice)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
