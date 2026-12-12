#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import Foundation
@testable import onebar

final class ModelTests: XCTestCase {
    // Golden logits produced by the published TUA-1 featurizer and PyTorch model at a179c4ca.
    // torch.backends.mha.set_fastpath_enabled(False) preserves the model's additive
    // per-head match bias. Torch 2.10's fused CPU eval treats it as a boolean mask.
    func testPointerParity() throws {
        let pointer = try XCTUnwrap(Pointer.shared)
        let cases: [(String, [(PointerItem.Kind,String)],Vector,Vector)] = [
            ("Click Add task",[(.button,"Add task"),(.button,"Add project"),(.textbox,"Search tasks"),(.link,"Projects")],
             [-11.968975,-14.062224,-4.001315,-24.393009],[2.580596,8.541133,-6.646788,-7.901617,-8.647218]),
            ("Find the budget report",[(.option,"Expense report"),(.tab,"All files"),(.textbox,"Find"),(.option,"Budget Report"),(.button,"Search")],
             [-18.918020,-17.232553,-16.834894,8.774194,-6.545633],[2.962045,2.430312,-6.849431,-7.916356,-7.953090]),
            ("Open Crème brûlée 🐦",[(.tab,"Home"),(.dropdown,"Settings"),(.link,"Crème brûlée 🐦"),(.button,"New"),(.checkbox,"Active")],
             [-4.747459,13.331817,-30.632071,-19.316641,-32.877125],[6.492231,-4.039773,-7.490354,-9.456178,-7.719534])
        ]
        for (task,labels,click,types) in cases {
            let items = labels.enumerated().map { i,pair in
                PointerItem(kind:pair.0, label:pair.1, value:pair.0 == .textbox ? "budget" : "", checked:pair.0 == .checkbox, focused:i == 2, bounds:CGRect(x:0.05,y:0.1+Double(i)*0.1,width:0.3,height:0.06))
            }
            let result = pointer.predict(task,items:items)
            XCTAssertEqual(result.click.count,click.count)
            for (a,b) in zip(result.click+result.type,click+types) { XCTAssertEqual(a,b,accuracy:0.001,task) }
        }
    }
    func testSemantics() throws {
        let potion = try XCTUnwrap(Potion.shared)
        let a = potion.encode("film")
        XCTAssertGreaterThan(Weights.dot(a,potion.encode("movie")),Weights.dot(a,potion.encode("backpack")))
    }
}
