import Foundation

@objc protocol KonturNetworkService {
    func enable(_ port: Int, reply: @escaping (String?) -> Void)
    func restore(reply: @escaping (String?) -> Void)
}

let konturNetworkServiceName = "local.kontur.network"
