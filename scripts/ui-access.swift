// Prints whether this session may drive (accessibility) and capture (screen) other apps. Never prompts.
import ApplicationServices
print("accessibility=\(AXIsProcessTrusted()) screen=\(CGPreflightScreenCaptureAccess())")
