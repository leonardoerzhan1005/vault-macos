import SwiftUI
import VaultAudit
import VaultModels
import VaultStore

/// A server drawn as a sheet of paper taped to the shelf: a colored header with the host,
/// a few lines of "page", and a PRODUCTION ribbon when it matters.
struct SiteCard: View {
    let connection: Connection
    let isSelected: Bool
    let width: CGFloat
    @Environment(AppEnvironment.self) private var env

    private var height: CGFloat { width * 1.28 }
    /// Small, stable tilt per server so the shelf looks hand-arranged.
    private var tilt: Double {
        let seed = connection.id.uuid.0 ^ connection.id.uuid.5
        return Double(Int(seed % 7) - 3) * 0.45
    }

    var body: some View {
        VStack(spacing: 7) {
            page
                .overlay(alignment: .topTrailing) { monitorBadge }
                .rotationEffect(.degrees(tilt))
                .padding(.top, 6)
            VStack(spacing: 1) {
                Text(connection.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 0, y: 1)
                    .lineLimit(1)
                Text(connection.address)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(width: width + 20)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.white.opacity(0.10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Classic.blueTop, lineWidth: 2))
                    .shadow(color: Classic.blueTop.opacity(0.7), radius: 8)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(connection.name), \(connection.address)\(connection.isProduction ? ", production" : "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Worst status of this server's monitored sites (nothing when none are monitored).
    @ViewBuilder
    private var monitorBadge: some View {
        if let status = env.monitor.status(ofConnection: connection.id) {
            Circle()
                .fill(StatusDot.color(status))
                .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                .frame(width: max(10, width * 0.11), height: max(10, width * 0.11))
                .shadow(color: .black.opacity(0.4), radius: 1, y: 1)
                .offset(x: 4, y: -4)
                .help(AuditView.title(status))
        }
    }

    private var accent: Color { connection.color.color ?? Color(white: 0.45) }

    private var page: some View {
        ZStack(alignment: .top) {
            // Paper
            Rectangle()
                .fill(LinearGradient(colors: [.white, Color(white: 0.92)], startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.55), radius: 7, x: 0, y: 5)
            VStack(alignment: .leading, spacing: 0) {
                header
                lines
                    .padding(.horizontal, width * 0.08)
                    .padding(.top, width * 0.08)
                Spacer(minLength: 0)
                footer
            }
            // Curled corner
            CurlShape()
                .fill(LinearGradient(colors: [Color(white: 0.78), Color(white: 0.98)], startPoint: .bottomTrailing, endPoint: .topLeading))
                .frame(width: width * 0.16, height: width * 0.16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .shadow(color: .black.opacity(0.25), radius: 1, x: -1, y: -1)
            // Tape
            Rectangle()
                .fill(Color(white: 0.97).opacity(0.55))
                .frame(width: width * 0.36, height: 13)
                .rotationEffect(.degrees(-3))
                .offset(y: -7)
                .shadow(color: .black.opacity(0.15), radius: 0.5)
            if connection.isProduction { ribbon }
        }
        .frame(width: width, height: height)
    }

    private var header: some View {
        HStack(spacing: 5) {
            Image(systemName: "server.rack")
                .font(.system(size: width * 0.09, weight: .semibold))
            Text(connection.host)
                .font(.system(size: max(8, width * 0.065), weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, width * 0.07)
        .frame(height: height * 0.2)
        .background(LinearGradient(colors: [accent.opacity(0.85), accent], startPoint: .top, endPoint: .bottom))
    }

    /// Faux page content; widths are stable per server.
    private var lines: some View {
        let bytes = Array(connection.name.utf8) + Array(connection.host.utf8)
        return VStack(alignment: .leading, spacing: width * 0.045) {
            ForEach(0..<6, id: \.self) { index in
                let value = bytes.isEmpty ? 128 : Int(bytes[index % bytes.count])
                Capsule()
                    .fill(Color(white: index == 0 ? 0.55 : 0.78))
                    .frame(width: width * (0.35 + Double(value % 45) / 100), height: index == 0 ? 5 : 3)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Image(systemName: authSymbol)
            Text(connection.username.isEmpty ? "SFTP" : connection.username)
                .lineLimit(1)
            Spacer(minLength: 0)
            if connection.isFavorite { Image(systemName: "star.fill").foregroundStyle(.yellow) }
        }
        .font(.system(size: max(7, width * 0.055)))
        .foregroundStyle(Color(white: 0.45))
        .padding(.horizontal, width * 0.07)
        .padding(.bottom, width * 0.07)
    }

    private var authSymbol: String {
        switch connection.authType {
        case .password: "key.horizontal"
        case .key: "key"
        case .agent: "person.badge.key"
        }
    }

    private var ribbon: some View {
        Text("PRODUCTION")
            .font(.system(size: max(7, width * 0.055), weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: width * 0.7, height: width * 0.09)
            .background(Color.red.shadow(.drop(color: .black.opacity(0.3), radius: 1, y: 1)))
            .rotationEffect(.degrees(35))
            .offset(x: width * 0.28, y: height * 0.12)
            .frame(width: width, height: height, alignment: .top)
            .clipped()
    }
}

/// Lower-right page corner folded up.
struct CurlShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY), control: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.25))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
