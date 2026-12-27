import SwiftUI
import NetworkExtension
import UniformTypeIdentifiers

@main
struct VeyaApp: App {
    var body: some Scene {
        WindowGroup {
            Home().preferredColorScheme(.dark).tint(.mintLight)
        }
    }
}

extension Color {
    static let night = Color(red: 0.045, green: 0.05, blue: 0.062)
    static let panel = Color(red: 0.097, green: 0.106, blue: 0.129)
    static let mintLight = Color(red: 0.59, green: 0.98, blue: 0.78)
}

private enum Sheet: Int, Identifiable {
    case add, pick, settings
    var id: Int {rawValue}
}

struct Home: View {
    @StateObject private var vm = Session()
    @State private var sheet: Sheet?
    @Environment(\.scenePhase) private var phase

    private var mark: some View {
        HStack(spacing: 8) {
            Image(systemName: "bolt.horizontal.fill").foregroundColor(.mintLight)
            Text("VEYA").font(.system(size: 19, weight: .black, design: .rounded)).tracking(3)
            Spacer()
            Button {sheet = .settings} label: {
                Image(systemName: "slider.horizontal.3").font(.title3).frame(width:44,height:44)
                    .foregroundColor(.white).background(Color.panel,in:Circle())
            }.accessibilityLabel("Настройки")
        }
    }

    private var power: some View {
        let empty = vm.profiles.nodes.isEmpty
        let active = vm.active
        let icon = empty ? "plus" : "power"
        let color: Color = active ? .mintLight : .white
        return VStack(spacing: 19) {
            Button {
                if empty && vm.idle {sheet = .add} else {vm.toggle()}
            } label: {
                ZStack {
                    Circle().stroke(color.opacity(0.12),lineWidth:1)
                    Circle().inset(by: 9).stroke(color.opacity(0.27),
                                                style: StrokeStyle(lineWidth:4, dash:[1.5,6]))
                    Circle().fill(active ? Color.mintLight : Color.panel).padding(22)
                    if vm.busy || vm.status == .disconnecting {
                        ProgressView().tint(active ? Color.night : .mintLight).scaleEffect(1.4)
                    } else {
                        Image(systemName:icon).font(.system(size:61,weight:.medium))
                            .foregroundColor(active ? Color.night : .mintLight)
                    }
                }.frame(width:218,height:218)
            }
            .buttonStyle(.plain)
            .disabled(vm.busy || vm.status == .disconnecting || !vm.available)
            .accessibilityLabel(empty ? "Добавить сервер" : (vm.idle ? "Подключить" : "Отключить"))
            VStack(spacing:6) {
                Text(vm.top).font(.title2.bold()).foregroundColor(color)
                Text(empty ? "Добавь сервер для подключения" :
                        (vm.idle ? "Нажми для подключения" : "Нажми для отключения"))
                    .foregroundColor(.secondary).font(.subheadline)
            }
        }
    }
    private var controls: some View {
        VStack(spacing:12) {
            if let node = vm.profiles.current {
                Button {sheet = .pick} label: {
                    HStack(spacing:14){
                        Image(systemName:"network").font(.title2).foregroundColor(.mintLight)
                        VStack(alignment:.leading,spacing:4) {
                            Text(node.title).lineLimit(1).font(.headline)
                            Text(node.kind + "  ·  " + (vm.idle ? "Сменить сервер" : "Активный профиль"))
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        if vm.editable {Image(systemName:"chevron.right").foregroundColor(.secondary)}
                    }
                    .padding(18).background(Color.panel,in:RoundedRectangle(cornerRadius:20))
                }.buttonStyle(.plain).disabled(!vm.editable)
            }
            HStack(spacing:10){
                Button {sheet = .add} label:{
                    Label("Добавить",systemImage:"plus").frame(maxWidth:.infinity,minHeight:36)
                }.buttonStyle(.borderedProminent).foregroundColor(.night)
                if let url = vm.profiles.subscription {
                    Button {vm.fetch(url)} label:{
                        Image(systemName:"arrow.clockwise").frame(width:32,height:36)
                    }.buttonStyle(.bordered).accessibilityLabel("Обновить подписку")
                }
            }.disabled(!vm.editable)
        }
    }
    var body: some View {
        GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                VStack(spacing:24) {
                    mark
                    Spacer(minLength: 4)
                    power
                    Spacer(minLength: 4)
                    controls
                }
                .padding(.horizontal,22).padding(.vertical,18)
                .frame(maxWidth:550,minHeight:geo.size.height)
                .frame(maxWidth:.infinity)
            }
        }
        .background(Color.night.ignoresSafeArea())
        .task {await vm.prepare()}
        .onChange(of:phase) { if $0 == .active {vm.sync()} }
        .sheet(item:$sheet) { which in
            switch which {
            case .pick: Nodes(vm:vm)
            case .add: AddView {input in sheet = nil;vm.fetch(input)}
            case .settings: Settings(vm:vm)
            }
        }
        .alert("Veya",isPresented:Binding(get:{vm.issue != nil && sheet == nil}, set:{if !$0 {vm.issue=nil}})) {
            Button("Понятно",role:.cancel){}
        } message: {Text(vm.issue ?? "")}
        .alert("Добавить серверы?",isPresented:Binding(get:{vm.preview != nil && sheet == nil},
              set:{if !$0 {vm.preview=nil}}), presenting:vm.preview) {result in
            Button("Импортировать"){vm.accept(result)}
            Button("Отмена",role:.cancel){}
        } message: {result in
            Text("Распознано — \(result.nodes.count). Пропущено — \(result.skipped)." +
                 (result.containsJSON ? "\nИз JSON будут взяты только серверы. Маршруты, цепочки и балансировка не переносятся." : "") +
                 (result.subscription != nil && vm.profiles.subscription != nil ? "\nСерверы предыдущей подписки будут заменены. Вручную добавленные останутся." : ""))
        }
    }
}

struct AddView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var picking = false
    @State private var error = false
    let submit: (String) -> Void
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Ссылка или JSON",text:$input,axis:.vertical)
                        .lineLimit(3...6).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .keyboardType(.URL).privacySensitive()
                    PasteButton(payloadType:String.self) {strings in input = strings.joined(separator:"\n")}
                        .tint(.mintLight)
                    Button {picking=true} label:{Label("Открыть файл",systemImage:"doc")}
                } header:{Text("Сервер или подписка HTTPS")}
                footer:{Text("VLESS, Trojan, VMess, Shadowsocks. Можно вставить несколько ссылок, список Base64 или JSON с выходами Xray. Зашифрованные ссылки INCY не поддерживаются.")}
                Section {
                    Button("Продолжить") {submit(input)}
                        .fontWeight(.semibold).disabled(input.isEmpty)
                } footer:{Text("Добавляй только проверенные источники. Сервер видит проходящий через него трафик. Для загрузки подписки Veya обратится к её адресу.")}
            }
            .navigationTitle("Импорт")
            .toolbar {ToolbarItem(placement:.cancellationAction){Button("Отмена"){dismiss()}}}
            .fileImporter(isPresented:$picking,allowedContentTypes:[.json,.plainText,.data]) { result in
                do {
                    let url=try result.get()
                    let access=url.startAccessingSecurityScopedResource()
                    defer {if access {url.stopAccessingSecurityScopedResource()}}
                    let fh=try FileHandle(forReadingFrom: url)
                    defer {try? fh.close()}
                    guard let d = try fh.read(upToCount: ProfileParser.limit+1),
                          d.count <= ProfileParser.limit,let text=String(data:d,encoding:.utf8)
                    else {throw ProfileIssue.invalid}
                    submit(text)
                } catch {self.error=true}
            }
            .alert("Нужен текстовый файл UTF-8 до 2 МБ",isPresented:$error){Button("ОК",role:.cancel){}}
        }
    }
}

struct Nodes: View {
    @ObservedObject var vm: Session
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss
    var visible: [Node] {
        search.isEmpty ? vm.profiles.nodes : vm.profiles.nodes.filter {
            $0.title.localizedCaseInsensitiveContains(search) || $0.kind.localizedCaseInsensitiveContains(search)
        }
    }
    var body: some View {
        NavigationStack {
            List(visible) {node in
                Button {vm.select(node);dismiss()} label:{
                    HStack {
                        VStack(alignment:.leading,spacing:5) {
                            Text(node.title).font(.headline).foregroundColor(.white).lineLimit(2)
                            Text(node.kind + (node.fromSubscription ? " · Подписка" : " · Вручную"))
                                .foregroundColor(.secondary).font(.caption)
                        }
                        Spacer()
                        if vm.profiles.selected==node.id { Image(systemName:"checkmark.circle.fill") }
                    }.padding(.vertical,4)
                }.disabled(!vm.editable)
                .swipeActions(allowsFullSwipe:false) {
                    Button("Удалить",role:.destructive){vm.remove(node.id)}.disabled(!vm.editable)
                }
            }.searchable(text:$search,prompt:"Название или протокол")
            .navigationTitle("Серверы")
            .toolbar {ToolbarItem(placement:.confirmationAction){Button("Готово"){dismiss()}}}
        }
    }
}

struct Settings: View {
    @ObservedObject var vm: Session
    @State private var confirm=false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Подключение") {
                    LabeledContent("Серверов",value:String(vm.profiles.nodes.count))
                    LabeledContent("Режим",value:"Весь трафик VPN")
                    LabeledContent("DNS",value:"Cloudflare")
                    LabeledContent("MTU",value:"1400")
                    LabeledContent("Обновления",value:"Вручную")
                }
                Section {
                    Text("Запускай VPN из Veya. Приложение передаёт выбранный профиль расширению при подключении. После блокировки экрана работающий туннель может продолжить работу.")
                    Text("Статус показывает состояние туннеля iOS. Доступность сервера проверяй, открыв сайт. При разрыве соединения возможен выход в сеть напрямую.")
                }.font(.subheadline)
                Section {
                    Button("Удалить все профили",role:.destructive){confirm=true}
                        .disabled(!vm.editable || vm.profiles.nodes.isEmpty)
                } footer:{Text("Профили хранятся локально с защитой данных iOS. Приложение не ведёт журнал трафика и не опрашивает список серверов.")}
                Section("Компоненты") {
                    Text("Veya 1.0  ·  Xray-core и libXray")
                    NavigationLink("Лицензии") {
                        ScrollView {
                            Text(Bundle.main.url(forResource:"Licenses",withExtension:"txt").flatMap {try? String(contentsOf:$0,encoding:.utf8)} ?? "MPL 2.0 / MIT").font(.caption).padding()
                        }.navigationTitle("Лицензии")
                    }
                }
            }.navigationTitle("О клиенте")
            .toolbar {ToolbarItem(placement:.confirmationAction){Button("Готово"){dismiss()}}}
            .confirmationDialog("Удалить серверы и подписку?",isPresented:$confirm,titleVisibility:.visible){
                Button("Удалить",role:.destructive){vm.clear();dismiss()}
            }
        }
    }
}
