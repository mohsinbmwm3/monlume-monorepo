import UIKit
@testable import MonLume

/// Invented statements. The layouts imitate each issuer's general shape; no real document was used, so passing here doesn't prove that a
/// real statement parses.
enum StatementFixtures {
    static let icici = """
    ICICI Bank  Amazon Pay Credit Card Statement
    Card number 4111 11XX XXXX 4821
    STATEMENT DATE  December 18, 2026
    PAYMENT DUE DATE  January 5, 2027
    Statement period : November 19, 2026 to December 18, 2026
    Previous Balance  ₹10,000.00
    Total Amount due  ₹8,618.00
    Minimum Amount due  ₹440.00
    Credit Limit (Including cash)  ₹2,00,000.00
    Date  SerNo.  Transaction Details  Reward Points  Amount (in ₹)
    20/11/2026  11020304051  BBPS Payment received  0  10,000.00 CR
    22/11/2026  11020304052  EXAMPLE GROCERS BANGALORE IN  25  2,500.00
    25/11/2026  11020304053  SAMPLE FUEL STATION IN  0  1,000.00
    28/11/2026  11020304054  SAMPLE STORE REFUND  -5  500.00 CR
    05/12/2026  11020304055  PHONE EMI <3/12>  0  5,000.00
    06/12/2026  11020304056  Interest Amount Amortization <3/12>  0  400.00
    06/12/2026  11020304057  IGST-CI@18%  0  72.00
    10/12/2026  11020304058  LATE PAYMENT FEE  0  100.00
    10/12/2026  11020304059  IGST-CI@18%  0  18.00
    15/12/2026  11020304060  CLOUD HOST US 1.00 USD  0  28.00
    """
    static let scapia = """
    Scapia Federal Credit Card
    Statement generated on  15 Dec 2026
    Billing period  16 Nov 2026 - 15 Dec 2026
    Card XXXX XXXX XXXX 7310
    Previous balance  ₹0.00
    Total amount due  ₹12,345.50
    Minimum amount due  ₹617.28
    Due date  02 Jan 2027
    18 Nov 2026 · 10:42 AM  EXAMPLE AIRWAYS  ₹12,000.00
    01 Dec 2026 · 09:05 PM  SAMPLE CAFE  ₹845.50
    03 Dec 2026 · 01:15 PM  SAMPLE CAFE REFUND  + ₹500.00
    """
    static let hsbc = """
    HSBC Credit Card Statement
    Statement date  12 DEC 2026
    Statement period  13 NOV 2026 To 12 DEC 2026
    XXXX XXXX XXXX 9005
    Payment due date  30 DEC 2026
    Opening balance  5,000.00
    Total payment due  4,250.75
    Minimum payment due  212.54
    15NOV  EXAMPLE BOOKS MUMBAI  1,250.75
    20NOV  PAYMENT THANK YOU  2,000.00 CR
    """
    static let rbl = """
    RBL Bank  SuperCard Credit Card
    Statement Date  20-12-2026
    Card No. XXXX-XXXX-XXXX-2468
    Payment Due Date  09-01-2027
    Opening Balance  1,000.00
    Total Amount Due  1,590.00
    Min. Amt. Due  100.00
    24 Nov 2026  EXAMPLE PHARMACY  500.00
    02 Dec 2026  ANNUAL FEE  76.27
    02 Dec 2026  GST  13.73
    """
    static let bank = """
    Example Cooperative Bank
    Account Number XXXXXXXX6789
    Opening Balance  50,000.00
    Date  Narration  Withdrawal  Deposit  Balance
    01/12/2026  SALARY EXAMPLE LTD  1,00,000.00  1,50,000.00
    03/12/2026  RENT TRANSFER  30,000.00  1,20,000.00
    05/12/2026  ATM CASH  5,000.00  1,15,000.00
    """
    static let cardCSV = """
    Statement Date,18/12/2026
    Previous Balance,"1,000.00"
    Total Amount Due,"1,750.50"
    Date,Transaction Details,Amount(in Rs),BillingAmountSign
    20/11/2026,"EXAMPLE GROCERS, BANGALORE","1,250.50",
    21/11/2026,PAYMENT RECEIVED,500.00,CR
    """
    static let bankCSV = "Date,Narration,Debit,Credit,Balance\r\n01/12/2026,\"UPI \"\"SHOP\"\"\",250.00,,\"9,750.00\"\r\n02/12/2026,REFUND,,50.00,\"9,800.00\"\r\n"

    /// Draws each cell at its own position, a column at a time, as real statement generators do.
    static func pdf(_ text: String, password: String? = nil) -> Data {
        let size = CGRect(x: 0, y: 0, width: 595, height: 842)
        let format = UIGraphicsPDFRendererFormat()
        if let password { format.documentInfo = [kCGPDFContextUserPassword as String: password, kCGPDFContextOwnerPassword as String: password + "-owner"] }
        let rows = text.split(separator: "\n").map { $0.components(separatedBy: "  ").filter { !$0.isEmpty } }
        let font = UIFont.systemFont(ofSize: 7)
        return UIGraphicsPDFRenderer(bounds: size, format: format).pdfData { c in
            c.beginPage()
            for column in 0..<(rows.map(\.count).max() ?? 0) {
                for (n, r) in rows.enumerated() where column < r.count {
                    // Later columns are placed from the right edge, so amounts line up whatever the row holds.
                    let x = column == 0 ? 30.0 : 555 - Double(r.count - column) * 110
                    (r[column] as NSString).draw(at: CGPoint(x: max(x, 30 + Double(column) * 95), y: 40 + Double(n) * 18), withAttributes: [.font: font])
                }
            }
        }
    }
}
