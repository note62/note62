// The global Safari looks for when the share sheet opens a page (NSExtensionJavaScriptPreprocessingFile).

import { readPage } from "./article.js";

globalThis.ExtensionPreprocessingJS = {
  run({ completionFunction }) {
    completionFunction(readPage(document, window));
  },
  finalize() {},
};
