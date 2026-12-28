# Screenshot Bookkeeping

Install the latest Shizhang, open it and connect your personal ledger, then create a new shortcut in the Shortcuts app named "Screenshot Bookkeeping".

| Step | Action | Parameters |
| --- | --- | --- |
| 1 | System → Take Screenshot | None |
| 2 | Shizhang → Recognize Screenshot Entry | Payment screenshot: the "Screenshot" from the previous step; Account name: exactly the same as the account name in Shizhang; Auto-post clear bills: enable as needed |

Before running, stay on the **payment details page** in WeChat, Alipay, or your bank card app, then run it with the Action Button, Back Tap, or Siri. The screenshot is taken before switching to Shizhang, and Shizhang uses the saved server connection.

When auto-posting is off, the recognized result goes to a draft; check the amount, date, merchant, currency, and account before saving. When it is on, only expenses with complete fields, a successful payment, a same-currency account, a clear category, and no duplicates are posted directly. Screenshots that failed, are pending payment, refunds, transfers, have multiple amounts, or unclear dates need manual review. Please test the recognition with a few bills first.

## Share Sheet Version

Create "Share Screenshot Bookkeeping", turn on "Show in Share Sheet", and set the accepted type to "Images". Add only the "Shizhang → Recognize Screenshot Entry" action and set "Payment screenshot" to "Shortcut Input". The other parameters are the same as above. In Photos, select a payment screenshot, tap Share, and run it.

## Model and Data

Uses the built-in Apple Vision OCR model and local field parsing; no general-purpose language model is included, and no Ollama, API key, or model download is needed. Supports Chinese and English text. Images are processed on device and are not stored in the ledger; the ledger only saves the extracted fields and an image checksum fingerprint. A lone $ is not assumed to be USD. Category suggestions use local keywords and saved merchant rules.

This is a fill-in action template; the app also includes the same instructions and native Shortcuts actions built in. It is not a signed `.shortcut` file that can be imported directly.
