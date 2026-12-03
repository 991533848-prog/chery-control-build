import Foundation
import CryptoKit

enum CarCfg {
    static let apiBase = "https://cloudrivechery.mychery.com"
    static let appId = "356309228802482809"
    static let version = "0100"
    // 构建时由 GitHub Actions 用仓库 Secrets 写入 Secrets.swift，源码里不放明文
    static let secret = Secrets.cherySecret
    static let token = Secrets.cheryToken
    static let userId = "3993235"
    static let vin = "LVVDC21BXSD202155"
    static let vehicleName = "艾瑞泽8"
    static let engineReady = false
}

enum CarError: LocalizedError {
    case text(String)
    var errorDescription: String? {
        if case .text(let s) = self { return s }
        return nil
    }
}

final class CarAPI {
    static let shared = CarAPI()
    private var cacheTime: Date = .distantPast
    private var cacheStatus: [String: Any]?

    // MARK: 签名
    static func randHex() -> String {
        let chars = Array("0123456789abcdef")
        return String((0..<32).map { _ in chars[Int.random(in: 0..<16)] })
    }

    static func sign(_ rid: String, _ data: String) -> String {
        let base = "appId=" + CarCfg.appId + "&data=" + data + "&requestId=" + rid
            + "&version=" + CarCfg.version + "&secretKey=" + CarCfg.secret
        let digest = SHA256.hash(data: Data(base.utf8))
        return Data(digest).base64EncodedString().uppercased()
    }

    // MARK: 请求
    private func call(_ path: String, inner: [String: Any]) async throws -> [String: Any] {
        guard !CarCfg.token.isEmpty, !CarCfg.secret.isEmpty else {
            throw CarError.text("未注入登录凭据（Secrets.swift 为空）")
        }
        let rid = Self.randHex()
        let data = try Self.jsonString(inner)
        let env: [String: Any] = [
            "appId": CarCfg.appId,
            "version": CarCfg.version,
            "requestId": rid,
            "data": data,
            "sign": Self.sign(rid, data),
        ]
        guard let url = URL(string: CarCfg.apiBase + path) else {
            throw CarError.text("接口地址无效")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue(CarCfg.token, forHTTPHeaderField: "access_token")
        req.setValue(CarCfg.userId, forHTTPHeaderField: "userId")
        req.setValue(String(Int(Date().timeIntervalSince1970 * 1000)), forHTTPHeaderField: "timestamp")
        req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        req.setValue("Runner/3.8.7 (com.digitalmall.chery; build:26112601; iOS 27.0.0) Alamofire/5.6.1",
                     forHTTPHeaderField: "User-Agent")
        req.httpBody = try Self.jsonData(env)

        let (raw, resp) = try await URLSession.shared.data(for: req)
        guard let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            throw CarError.text("网关返回异常（HTTP \(code)）")
        }
        let resultCode = "\(obj["resultCode"] ?? "")"
        if resultCode != "200" {
            throw CarError.text(resultCode + " " + "\(obj["resultMessage"] ?? "请求失败")")
        }
        return obj
    }

    // MARK: 业务
    func status(force: Bool) async throws -> [String: Any] {
        if !force, let cached = cacheStatus, Date().timeIntervalSince(cacheTime) < 20 {
            return cached
        }
        let res = try await call("/cheryAppData/vehicleRealtimeData/getVehicleConditionData",
                                 inner: ["userId": CarCfg.userId, "vin": CarCfg.vin])
        guard let s = res["data"] as? String,
              let d = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else {
            throw CarError.text("车况数据解析失败")
        }
        let st = normalize(d)
        cacheStatus = st
        cacheTime = Date()
        return st
    }

    func door(unlock: Bool) async throws -> [String: Any] {
        let res = try await call("/cheryAppControl/vehicleRemoteControl/vehicleCommand/doorState",
                                 inner: ["doorState": unlock ? "1" : "0",
                                         "userId": CarCfg.userId,
                                         "vin": CarCfg.vin])
        cacheTime = .distantPast
        return Self.subDict(res["data"])
    }

    func engine(start: Bool) async throws -> [String: Any] {
        guard CarCfg.engineReady else {
            throw CarError.text("远程启动待接线：engineState 参数结构还没确认")
        }
        var inner: [String: Any] = ["engineState": start ? "1" : "0"]
        inner["userId"] = CarCfg.userId
        inner["vin"] = CarCfg.vin
        let res = try await call("/cheryAppControl/vehicleRemoteControl/vehicleCommand/engineState",
                                 inner: inner)
        cacheTime = .distantPast
        return Self.subDict(res["data"])
    }

    // MARK: 工具
    static func jsonData(_ obj: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: obj, options: [])
    }

    static func jsonString(_ obj: Any) throws -> String {
        let d = try jsonData(obj)
        return String(data: d, encoding: .utf8) ?? "{}"
    }

    static func subDict(_ v: Any?) -> [String: Any] {
        if let s = v as? String, let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] {
            return o
        }
        if let o = v as? [String: Any] { return o }
        return [:]
    }

    private func str(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    private func intv(_ v: Any?) -> Any {
        if let t = str(v), let n = Int(t) { return n }
        return NSNull()
    }

    private func onoff(_ v: Any?) -> Any {
        guard let t = str(v), t != "0xFF", t != "255", t != "" else { return NSNull() }
        return t == "1"
    }

    private func openclose(_ v: Any?) -> Any {
        guard let t = str(v), t != "0xFF", t != "255", t != "" else { return NSNull() }
        return t == "1"
    }

    private func windowState(_ v: Any?) -> Any {
        guard let t = str(v), t != "0xFF", t != "255", t != "" else { return NSNull() }
        switch t {
        case "1": return true
        case "0", "2": return false
        default: return NSNull()
        }
    }

    private func normalize(_ d: [String: Any]) -> [String: Any] {
        let doorLock = str(d["doorLock"])
        let locked: Any = (doorLock == nil || doorLock == "0xFF" || doorLock == "")
            ? NSNull() : (doorLock == "0")

        let doors: [String: Any] = [
            "frontLeft": openclose(d["frontLeftDoor"]),
            "frontRight": openclose(d["frontRightDoor"]),
            "rearLeft": openclose(d["backLeftDoor"]),
            "rearRight": openclose(d["backRightDoor"]),
            "trunk": openclose(d["trunkDoor"]),
            "hood": openclose(d["hood"]),
        ]
        let windows: [String: Any] = [
            "frontLeft": windowState(d["frontLeftWindowState"]),
            "frontRight": windowState(d["frontRightWindowState"]),
            "rearLeft": windowState(d["backLeftWindowState"]),
            "rearRight": windowState(d["backRightWindowState"]),
        ]
        let tyre: [String: Any] = [
            "fl": intv(d["leftFrontTyrekPa"]),
            "fr": intv(d["rightFrontTyrekPa"]),
            "rl": intv(d["leftRearTyrekPa"]),
            "rr": intv(d["rightRearTyrekPa"]),
        ]
        var pos: [String: Any] = [:]
        pos["lat"] = d["lat"] ?? NSNull()
        pos["lon"] = d["lon"] ?? NSNull()

        var out: [String: Any] = [
            "vin": d["vin"] ?? NSNull(),
            "updatedAt": (d["systemDatetime"] as? String) ?? (d["time"] as? String) ?? NSNull(),
            "locked": locked,
            "engine": onoff(d["engineState"]),
            "aircon": onoff(d["airState"]),
            "doors": doors,
            "windows": windows,
            "sunroof": windowState(d["sunroofState"]),
            "fuel": intv(d["oilSurplus"]),
            "range": intv(d["mileageSurplus"]),
            "odometer": intv(d["odometer"]),
            "avgFuel": d["averageFuel"] ?? NSNull(),
            "tyre": tyre,
            "pos": pos,
            "raw": d,
            "vehicleName": CarCfg.vehicleName,
            "engineReady": CarCfg.engineReady,
        ]
        if let exp = Self.tokenExp() { out["tokenExp"] = exp }
        return out
    }

    static func tokenExp() -> Int? {
        let parts = CarCfg.token.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = obj["exp"] as? NSNumber else { return nil }
        return exp.intValue
    }
}
