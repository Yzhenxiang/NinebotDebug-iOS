import Foundation
import CryptoKit
import CommonCrypto

typealias Bytes = [UInt8]

/// 类描述：将通信失败原因直接呈现在操作界面。
struct Fault: LocalizedError {
    /// 失败原因
    let errorDescription: String?
    /// 创建错误|message 中文说明
    init(_ message: String) { errorDescription = message }
}

/// 类描述：定义板地址和公共指令。
enum Wire {
    static let header: Bytes = [0x5a,0xa5]
    static let phone: UInt8 = 0x3e, controller: UInt8 = 4, dis: UInt8 = 1, tft: UInt8 = 0x23
    static let identity: UInt8 = 0x5b, pair: UInt8 = 0x5c, login: UInt8 = 0x5d
    static let read: UInt8 = 1, write: UInt8 = 2, readAck: UInt8 = 4, writeAck: UInt8 = 5
    static let begin: UInt8 = 7, packet: UInt8 = 8, verify: UInt8 = 9, reset: UInt8 = 10, ack: UInt8 = 11
    static let extra = 13, tcpExtra = 9, prefixSize = 7

    /// 组装发往指定板的明文|board 目标板|cmd 命令|index 参数或包序号|body 数据区|>协议帧
    static func frame(_ board: UInt8, _ cmd: UInt8, _ index: UInt8 = 0, _ body: Bytes = []) -> Bytes {
        header + [UInt8(body.count),phone,board,cmd,index] + body
    }

    /// 将整数写为小端字节|value 整数|size 字节数|>小端序列
    static func le(_ value: Int, _ size: Int = 2) -> Bytes {
        (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }
}

extension Array where Element == UInt8 {
    /// 读取小端无符号短整数|i 字节位置|>整数
    func getWord(_ i: Int) -> Int { Int(self[i]) | (Int(self[i+1]) << 8) }
    /// 读取小端有符号整数|i 字节位置|>带符号包索引或测量值
    func getInt(_ i: Int) -> Int { Int(Int32(truncatingIfNeeded: getWord(i) | getWord(i+2) << 16)) }
    /// 数据区
    var payload: Bytes { Array(dropFirst(Wire.prefixSize)) }
}

/// 类描述：按报文长度从任意分片中恢复连续帧。
struct FrameBuffer {
    /// 未消费的字节
    private var buffer = Bytes()
    /// 拼接并分离所有完整帧|chunk 本次接收数据|extra 协议固定开销|>完整帧列表
    mutating func listFrames(_ chunk: Bytes, extra: Int = Wire.extra) -> [Bytes] {
        buffer += chunk
        var result = [Bytes]()
        while buffer.count >= 3 {
            guard buffer.starts(with: Wire.header) else { buffer.removeFirst(); continue }
            let count = Int(buffer[2]) + extra
            guard buffer.count >= count else { break }
            result.append(Array(buffer.prefix(count)))
            buffer.removeFirst(count)
        }
        return result
    }
}

/// 类描述：实现原版 Encryption2 初始帧、会话加密和消息鉴别。
struct Encryption2 {
    private static let seed: Bytes = [0x97,0xcf,0xb8,0x02,0x84,0x41,0x43,0xde,0x56,0,0x2b,0x3b,0x34,0x78,0x0a,0x5d]
    private static let block = 16
    /// 配对阶段采用广播名尾部
    let pairing: Bytes
    /// 初始掩码
    private let mask: Bytes
    /// 当前会话密钥
    private var key = Bytes()
    /// 本次车辆随机参数
    private var auth = Bytes()
    /// 派生初始掩码|name 完整蓝牙广播名
    init(_ name: String) throws {
        guard !name.isEmpty else { throw Fault("设备未广播名称") }
        let ascii = name.utf16.map { UInt8($0 <= 127 ? $0 : 63) }
        let first = Array((ascii + Bytes(repeating: 0,count: Self.block)).prefix(Self.block))
        pairing = ascii.count > Self.block ? Array(ascii.suffix(Self.block)) : first
        mask = try Self.aes(Self.getKey(first + Self.seed), Self.seed)
    }
    /// 更新会话|password 认证材料|parameter 车辆随机参数
    mutating func establish(_ password: Bytes, _ parameter: Bytes) throws {
        guard password.count == Self.block, parameter.count == Self.block else { throw Fault("认证参数长度错误") }
        key = Self.getKey(password + parameter)
        auth = parameter
    }
    /// 提取兼容上游的摘要前缀|data 原始材料|>分组密钥
    private static func getKey(_ data: Bytes) -> Bytes { Array(Insecure.SHA1.hash(data: Data(data)).prefix(block)) }
    /// 加密一个完整分组|key 会话密钥|input 单个分组|>加密结果
    private static func aes(_ key: Bytes, _ input: Bytes) throws -> Bytes {
        var out = Bytes(repeating: 0,count: block), n = 0
        let code = CCCrypt(CCOperation(kCCEncrypt),CCAlgorithm(kCCAlgorithmAES),CCOptions(kCCOptionECBMode),key,block,nil,input,block,&out,block,&n)
        guard code == kCCSuccess, n == block else { throw Fault("分组加密失败") }
        return out
    }
    /// 变换初始帧|frame 初始报文|decode 是否解码|>初始密文或明文
    func initial(_ frame: Bytes, decode: Bool = false) throws -> Bytes {
        guard frame.count >= 7, frame.starts(with: Wire.header), frame.count == Int(frame[2]) + (decode ? Wire.extra : Wire.prefixSize) else { throw Fault("身份帧格式错误") }
        var body = Array(frame.dropLast(decode ? 6 : 0))
        for i in 3..<body.count { body[i] ^= mask[(i-3) % Self.block] }
        if decode { return body }
        let sum = frame.dropFirst(3).reduce(0) { $0 + Int($1) }
        return body + [0,0] + Wire.le(~sum) + [0,0]
    }
    /// 计算计数器掩码和认证标签|frame 待转换帧|counter 消息序号|decode 是否解码|>明文或带鉴别码的密文
    func transform(_ frame: Bytes, _ counter: Int, decode: Bool = false) throws -> Bytes {
        guard !key.isEmpty, (0...65535).contains(counter), frame.count >= 7, frame.starts(with: Wire.header), frame.count == Int(frame[2]) + (decode ? Wire.extra : Wire.prefixSize) else { throw Fault("会话无效或计数器已用尽，请重新连接") }
        let seq = Array(Wire.le(counter).reversed())
        var block: Bytes = [1,0,0] + seq + Array(auth.prefix(8)) + [0,0,0]
        var result = Array(frame.dropLast(decode ? 6 : 0))
        for start in stride(from: 3,to: result.count,by: Self.block) {
            block[15] += 1
            let pad = try Self.aes(key,block)
            for i in start..<min(start+Self.block,result.count) { result[i] ^= pad[i-start] }
        }
        // 认证码以明文为输入，帧头和数据分别补齐。
        let plain = decode ? result : frame
        block[0] = 0x59
        block[15] = UInt8(truncatingIfNeeded: plain.count-3)
        var state = try Self.aes(key,block)
        for start in [-13] + Array(stride(from: 3,to: plain.count,by: Self.block)) {
            let offset = max(0,start)
            for i in offset..<min(start+Self.block,plain.count) { state[i-offset] ^= plain[i] }
            state = try Self.aes(key,state)
        }
        block[0] = 1
        block[15] = 0
        let pad = try Self.aes(key,block)
        let tag = (0..<4).map { state[$0] ^ pad[$0] }
        if decode {
            let received = frame.dropLast(2).suffix(4)
            guard zip(tag,received).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else { throw Fault("车辆响应鉴别码不匹配") }
            return result
        }
        return result + tag + seq
    }
}
