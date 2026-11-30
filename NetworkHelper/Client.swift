import Foundation

@main struct NetworkClient {
    static func main() {
        guard CommandLine.arguments.count == 2, let port = Int(CommandLine.arguments[1]),
              (1024...65535).contains(port) else { exit(64) }

        let connection = NSXPCConnection(machServiceName: konturNetworkServiceName, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: KonturNetworkService.self)
        connection.resume()
        defer { connection.invalidate() }

        if let problem = request(connection, { service, reply in service.enable(port, reply: reply) }) {
            print(problem)
            exit(1)
        }
        print("READY")
        fflush(nil)
        while true {
            let input = readLine()
            if let problem = request(connection, { service, reply in service.restore(reply: reply) }) {
                print(problem)
                fflush(nil)
                if input == nil { exit(1) }
            } else {
                print("RESTORED")
                return
            }
        }
    }

    private static func request(_ connection: NSXPCConnection,
                                _ action: (KonturNetworkService, @escaping (String?) -> Void) -> Void) -> String? {
        var problem: String?
        let proxy = connection.synchronousRemoteObjectProxyWithErrorHandler { error in
            problem = "Нет связи с сетевой службой Контура: " + error.localizedDescription
        }
        guard let service = proxy as? KonturNetworkService else { return problem ?? "Сетевая служба недоступна" }
        action(service) { problem = $0 }
        return problem
    }
}
