import Darwin
import Foundation

struct ItemInfo {
    let physical: Int64
    let logical: Int64
    let isCloud: Bool
    let isDir: Bool
    let status: String?
    let pct: Int?
}

struct DirAccum {
    var physical: Int64 = 0
    var logical: Int64 = 0
    var hasDataless: Bool = false
    var isDownloading: Bool = false
    var isUploading: Bool = false
}

let ubiKeys: Set<URLResourceKey> = [
    .ubiquitousItemDownloadingStatusKey,
    .ubiquitousItemIsDownloadingKey,
    .ubiquitousItemIsUploadingKey
]

let home = NSHomeDirectory()
let desktopPrefix = home + "/Desktop"
let documentsPrefix = home + "/Documents"
let downloadsPrefix = home + "/Downloads"

let desktopUrl = URL(fileURLWithPath: desktopPrefix)
let documentsUrl = URL(fileURLWithPath: documentsPrefix)
let downloadsUrl = URL(fileURLWithPath: downloadsPrefix)

let isDesktopCloud = ((try? desktopUrl.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem ?? false) ||
                     desktopUrl.resolvingSymlinksInPath().path.contains("/Library/Mobile Documents")
let isDocumentsCloud = ((try? documentsUrl.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem ?? false) ||
                       documentsUrl.resolvingSymlinksInPath().path.contains("/Library/Mobile Documents")
let isDownloadsCloud = ((try? downloadsUrl.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem ?? false) ||
                       downloadsUrl.resolvingSymlinksInPath().path.contains("/Library/Mobile Documents")

func isPathInCloud(url: URL) -> Bool {
    let p = url.path
    if p.contains("/Library/Mobile Documents") || p.contains("/com~apple~CloudDocs") {
        return true
    }
    if isDesktopCloud && (p == desktopPrefix || p.hasPrefix(desktopPrefix + "/")) {
        return true
    }
    if isDocumentsCloud && (p == documentsPrefix || p.hasPrefix(documentsPrefix + "/")) {
        return true
    }
    if isDownloadsCloud && (p == downloadsPrefix || p.hasPrefix(downloadsPrefix + "/")) {
        return true
    }
    
    let resolved = url.resolvingSymlinksInPath()
    let rp = resolved.path
    if rp.contains("/Library/Mobile Documents") || rp.contains("/com~apple~CloudDocs") {
        return true
    }
    if let vals = try? url.resourceValues(forKeys: [.isUbiquitousItemKey]), vals.isUbiquitousItem == true {
        return true
    }
    if let vals = try? resolved.resourceValues(forKeys: [.isUbiquitousItemKey]), vals.isUbiquitousItem == true {
        return true
    }
    return false
}

func hasPinnedAttribute(path: String) -> Bool {
    return getxattr(path, "com.apple.fileprovider.pinned#PX", nil, 0, 0, 0) >= 0 ||
           getxattr(path, "com.apple.fileprovider.pinned", nil, 0, 0, 0) >= 0
}

func isFileDataless(_ st: stat) -> Bool {
    if (st.st_flags & 0x40000000) != 0 {
        return true
    }
    if st.st_blocks == 0 && st.st_size > 0 {
        return true
    }
    return false
}

func collectDatalessFiles(paths: [String]) -> [URL] {
    var datalessUrls: [URL] = []
    let fm = FileManager.default
    for rawPath in paths {
        let u = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath()
        var st = stat()
        if lstat(u.path, &st) != 0 { continue }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFDIR {
            if let enumerator = fm.enumerator(at: u, includingPropertiesForKeys: nil, options: []) {
                for case let fileUrl as URL in enumerator {
                    var fst = stat()
                    if lstat(fileUrl.path, &fst) == 0 {
                        let fmode = fst.st_mode & S_IFMT
                        if fmode != S_IFDIR && fmode != S_IFLNK && isFileDataless(fst) {
                            datalessUrls.append(fileUrl)
                        }
                    }
                }
            }
        } else if mode != S_IFLNK {
            if isFileDataless(st) {
                datalessUrls.append(u)
            }
        }
    }
    return datalessUrls
}

func materializeFileSynchronously(url: URL) -> Bool {
    try? FileManager.default.startDownloadingUbiquitousItem(at: url)

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/brctl")
    proc.arguments = ["download", url.path]
    try? proc.run()
    proc.waitUntilExit()

    let fd = Darwin.open(url.path, O_RDONLY)
    if fd >= 0 {
        var buf = [UInt8](repeating: 0, count: 4096)
        _ = Darwin.read(fd, &buf, buf.count)
        Darwin.close(fd)
    }

    let deadline = Date().addingTimeInterval(180.0)
    while Date() < deadline {
        var st = stat()
        if lstat(url.path, &st) == 0 && !isFileDataless(st) {
            return true
        }
        Thread.sleep(forTimeInterval: 0.2)
    }
    return false
}

func inspectSingleFile(url: URL, isInsideCloud: Bool) -> ItemInfo {
    let path = url.path
    var st = stat()
    if lstat(path, &st) != 0 {
        return ItemInfo(physical: 0, logical: 0, isCloud: isInsideCloud, isDir: false, status: nil, pct: nil)
    }
    let phys = Int64(st.st_blocks) * 512
    let log = Int64(st.st_size)
    var status: String? = nil
    var pct: Int? = nil
    
    if isInsideCloud {
        let isDataless = isFileDataless(st)
        var isDl = false
        var isUl = false
        if let vals = try? url.resourceValues(forKeys: ubiKeys) {
            isDl = vals.ubiquitousItemIsDownloading ?? false
            isUl = vals.ubiquitousItemIsUploading ?? false
        }
        let isPinned = hasPinnedAttribute(path: path)
        
        if isDl {
            status = "downloading"
            if log > 0 { pct = min(99, Int((Double(phys) / Double(log)) * 100)) }
        } else if isUl {
            status = "uploading"
        } else if isPinned {
            status = "pinned"
        } else if isDataless {
            status = "cloud_only"
        } else {
            status = "downloaded"
        }
    }
    return ItemInfo(physical: phys, logical: log, isCloud: isInsideCloud, isDir: false, status: status, pct: pct)
}

// 바텀업(Post-order) 재귀 디렉토리 탐색:
// 가장 깊은 하위 폴더부터 먼저 용량을 확정하면서 위로 합산해 올라오므로,
// 상위 폴더 1번 스캔으로 내부의 모든 하위 폴더 용량까지 한 번에 캐싱됨 (중복 재계산 원천 제거)
let maxCacheEmitDepth = 5

func walkDirectoryBottomUp(
    realPath: String,
    aliasPath: String?,
    isInsideCloud: Bool,
    depth: Int,
    emitSubitems: Bool,
    results: inout [String: ItemInfo]
) -> DirAccum {
    var accum = DirAccum()

    guard let dir = opendir(realPath) else {
        return accum
    }
    defer { closedir(dir) }

    while let entryPtr = readdir(dir) {
        let name = withUnsafePointer(to: &entryPtr.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(entryPtr.pointee.d_namlen) + 1) {
                String(cString: $0)
            }
        }
        if name == "." || name == ".." {
            continue
        }

        let childReal = realPath == "/" ? "/\(name)" : "\(realPath)/\(name)"
        let childAlias: String? = aliasPath != nil ? "\(aliasPath!)/\(name)" : nil

        var st = stat()
        if lstat(childReal, &st) != 0 {
            continue
        }

        let mode = st.st_mode & S_IFMT
        if mode == S_IFLNK {
            continue
        } else if mode == S_IFDIR {
            // .git 이나 node_modules 내부의 수천 개 서브폴더는 합산만 하고 개별 캐시 엔트리 출력은 생략
            let skipChildEmit = !emitSubitems || name == ".git" || name == "node_modules"
            let childAccum = walkDirectoryBottomUp(
                realPath: childReal,
                aliasPath: childAlias,
                isInsideCloud: isInsideCloud,
                depth: depth + 1,
                emitSubitems: !skipChildEmit && (depth + 1 <= maxCacheEmitDepth),
                results: &results
            )
            accum.physical += childAccum.physical
            accum.logical += childAccum.logical
            if childAccum.hasDataless { accum.hasDataless = true }
            if childAccum.isDownloading { accum.isDownloading = true }
            if childAccum.isUploading { accum.isUploading = true }
        } else {
            let phys = Int64(st.st_blocks) * 512
            let log = Int64(st.st_size)
            accum.physical += phys
            accum.logical += log

            let isDlFile = isInsideCloud && isFileDataless(st)
            if isDlFile {
                accum.hasDataless = true
            }

            // 상위/직계 하위 폴더의 개별 iCloud 파일 상태도 함께 캐싱
            if isInsideCloud && emitSubitems && depth <= 2 {
                let isPinned = hasPinnedAttribute(path: childReal)
                let fileStatus = isPinned ? "pinned" : (isDlFile ? "cloud_only" : "downloaded")
                let fInfo = ItemInfo(
                    physical: phys,
                    logical: log,
                    isCloud: true,
                    isDir: false,
                    status: fileStatus,
                    pct: nil
                )
                results[childReal] = fInfo
                if let ca = childAlias, ca != childReal {
                    results[ca] = fInfo
                }
            }
        }
    }

    if emitSubitems || depth == 0 {
        var status: String? = nil
        var pct: Int? = nil
        if isInsideCloud {
            let hasPinned = hasPinnedAttribute(path: realPath)
            if accum.isDownloading {
                status = "downloading"
                if accum.logical > 0 {
                    pct = min(99, Int((Double(accum.physical) / Double(accum.logical)) * 100))
                }
            } else if accum.isUploading {
                status = "uploading"
            } else if hasPinned {
                status = "pinned"
            } else if accum.hasDataless || (accum.physical == 0 && accum.logical > 0) {
                status = "cloud_only"
            } else {
                status = "downloaded"
            }
        }

        let dirInfo = ItemInfo(
            physical: accum.physical,
            logical: accum.logical,
            isCloud: isInsideCloud,
            isDir: true,
            status: status,
            pct: pct
        )
        results[realPath] = dirInfo
        if let al = aliasPath, al != realPath {
            results[al] = dirInfo
        }
    }

    return accum
}

let args = CommandLine.arguments
if args.count < 2 { exit(1) }

if args[1] == "--has-dataless" {
    let paths = Array(args.dropFirst(2))
    let dl = collectDatalessFiles(paths: paths)
    print(dl.isEmpty ? "0" : "\(dl.count)")
    exit(0)
}

if args[1] == "--materialize" {
    let paths = Array(args.dropFirst(2))
    let dl = collectDatalessFiles(paths: paths)
    if dl.isEmpty {
        print("OK")
        exit(0)
    }
    for u in dl {
        if !materializeFileSynchronously(url: u) {
            print("TIMEOUT")
            exit(2)
        }
    }
    print("OK")
    exit(0)
}

var mode = "single"
var targetPath = args[1]
if args.count >= 3 && (args[1] == "--single" || args[1] == "--files-only" || args[1] == "--batch") {
    mode = String(args[1].dropFirst(2))
    targetPath = args[2]
}

let targetUrl = URL(fileURLWithPath: targetPath).standardizedFileURL
let resolvedTargetUrl = targetUrl.resolvingSymlinksInPath()
let fm = FileManager.default

var targetSt = stat()
if stat(targetUrl.path, &targetSt) != 0 {
    if lstat(targetUrl.path, &targetSt) != 0 {
        exit(0)
    }
}

let isCloud = isPathInCloud(url: targetUrl) || isPathInCloud(url: resolvedTargetUrl)
let isDir = (targetSt.st_mode & S_IFMT) == S_IFDIR

var results: [String: ItemInfo] = [:]

if isDir {
    if mode == "files-only" {
        if let entries = try? fm.contentsOfDirectory(at: resolvedTargetUrl, includingPropertiesForKeys: nil, options: [.skipsPackageDescendants]) {
            for entry in entries {
                var st = stat()
                if lstat(entry.path, &st) == 0 {
                    let entryMode = st.st_mode & S_IFMT
                    if entryMode != S_IFDIR && entryMode != S_IFLNK {
                        let childIsCloud = isCloud || isPathInCloud(url: entry)
                        let itemInfo = inspectSingleFile(url: entry, isInsideCloud: childIsCloud)
                        results[entry.path] = itemInfo
                        if targetUrl.path != resolvedTargetUrl.path {
                            let aliasPath = targetUrl.path + "/" + entry.lastPathComponent
                            results[aliasPath] = itemInfo
                        }
                    }
                }
            }
        }
    } else {
        // 바텀업(Post-order) 방식으로 가장 깊은 하위 폴더부터 계산하며 올라오고,
        // 중간 경로의 모든 하위 폴더 용량과 상태를 한 번에 results에 기록함
        let alias = (targetUrl.path != resolvedTargetUrl.path) ? targetUrl.path : nil
        _ = walkDirectoryBottomUp(
            realPath: resolvedTargetUrl.path,
            aliasPath: alias,
            isInsideCloud: isCloud,
            depth: 0,
            emitSubitems: true,
            results: &results
        )
    }
} else {
    let fileInfo = inspectSingleFile(url: resolvedTargetUrl, isInsideCloud: isCloud)
    results[targetUrl.path] = fileInfo
    if targetUrl.path != resolvedTargetUrl.path {
        results[resolvedTargetUrl.path] = fileInfo
    }
}

for (path, item) in results {
    let cloudFlag = item.isCloud ? "1" : "0"
    let dirFlag = item.isDir ? "1" : "0"
    let st = item.status ?? "-"
    let pctVal = item.pct ?? 0
    print("\(path)\t\(item.physical)\t\(item.logical)\t\(cloudFlag)\t\(dirFlag)\t\(st)\t\(pctVal)")
}
