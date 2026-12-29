import Foundation

@main enum LedgerTests {
    static func main() {
        func item(_ app: String,_ id: String) -> AppTarget {
            AppTarget(name: app, bundleID: id, url: URL(fileURLWithPath:"/Applications/"+app+".app"), version:"1")
        }
        let one = item("Alpha","org.sample.alpha")
        let copy = item("Other Alpha","org.sample.Alpha")
        let other = item("Bravo","org.sample.bravo")
        let values = AppStorage(cache: 20,settings: 5,data: 44,protectedCount: 1)
        let sizes: [String:Int64] = [one.id: 100, other.id: 50, copy.id: 82]
        let data = [one.id: values, copy.id: values, other.id: AppStorage(cache: 1)]
        let normal = StorageLedger([one,other], sizes: sizes,related:data)
        precondition(normal.total == 220 && normal.totals[one.id] == 169 && normal.hidden == 1)
        precondition(normal.programs == 150 && normal.partial == [one.id] && normal.missing == 1)
        let conflict = StorageLedger([one,other,copy],sizes:sizes,related:data)
        precondition(conflict.total == 233 && conflict.shared == [one.id,copy.id] && conflict.missing == 2)
        let missing = StorageLedger([one,other],sizes: [:],related:data)
        precondition(missing.total == 70 && missing.totals.isEmpty && missing.missing == 2)
        precondition(StorageLedger.add(.max-1,2) == .max)
        print("PASS 占用概览按分类汇总，重复安装不重复计量，未知项、受保护项与溢出处理")
    }
}
