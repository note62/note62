import Foundation
import N62CLI

let code = await N62Runner.run(Array(CommandLine.arguments.dropFirst()))
exit(code)
