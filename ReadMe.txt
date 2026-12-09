ROBLOX ACCOUNT MANAGER FOR MAC
==============================

A Mac version of Roblox Account Manager. Save several Roblox accounts, join games
with one click, and run more than one account at the same time.

You need:
  - macOS 14 (Sonoma) or newer. Works on both Apple Silicon and Intel Macs.
  - Roblox installed from roblox.com/download, and opened at least once.


1. INSTALL
----------
1. Unzip the file and drag "Roblox Account Manager.app" into your Applications folder.
2. The first time, open it like this (it isn't from the App Store, so macOS checks first):
   - Right-click (or Control-click) the app, choose Open, then click Open again.
   - If macOS only offers "Move to Trash" or "Done": open System Settings,
     go to Privacy & Security, scroll down, click "Open Anyway" next to
     Roblox Account Manager, then open the app again.
   - If macOS says the app "is damaged": open Terminal and run this line, then try again:
       xattr -dr com.apple.quarantine "/Applications/Roblox Account Manager.app"
After the first time, it opens normally with a double-click.


2. ADD YOUR ACCOUNTS
--------------------
- Add Account > Sign In: a Roblox sign-in window opens. Sign in, and the window closes
  by itself. If it doesn't, click "I've Signed In".
- Add Account > Import Cookies: paste .ROBLOSECURITY cookies, one per line.
- Coming from the Windows Account Manager? Use Add Account > Import AccountData.json.
  The Windows file must be saved without encryption first (the app tells you how if not).


3. JOIN A GAME
--------------
1. Click an account (Shift/Command-click to pick several).
2. Type or paste a Place ID (or a game link) on the right. Add a Job ID to join a
   specific server, or leave it empty for any server.
3. Click Join Server.

Running several accounts at once:
- Each account gets its own separate copy of Roblox, so they don't close each other.
- The first time an account joins, it signs in. Roblox only allows about one sign-in
  every 40 seconds, so the app waits between new accounts and shows a countdown.
- After that, accounts join straight away without signing in again.
- macOS will ask whether "Roblox Account Manager" may control each Roblox copy.
  Click OK. It's how the app tells an already signed-in copy which game to join.
- You can still play your own Roblox (for example joined from the website) next to
  the manager's accounts.


4. PER-ACCOUNT OPTIONS (right-click an account)
-----------------------------------------------
- Set Max FPS: cap the frame rate (for example 15 to save power on alts), or set a
  higher number to go past 60.
- Low Graphics: the account starts at graphics quality 1 ("Low" shows in the Gfx
  column). This is the best way to make alts use less memory (RAM).
- Set RAM Limit: warns you (or closes that Roblox window, see Settings) when the
  account uses more memory than you set. macOS can't cap an app's memory, so this
  only warns or closes.
- Open Browser: a web browser signed in as that account.
These settings apply the next time the account joins.


5. GOOD TO KNOW
---------------
- Roblox updates are paused while this app is open, because an update closes every
  Roblox window. To update, click "Update Roblox". It checks for a newer version,
  asks first (updating closes every Roblox window, including your own), then installs
  it. When a new version is out, the button says "Update Roblox (new version)".
  Updates also resume when you quit the app (Command-Q).
- After a Roblox update, macOS asks once more whether the app may control each
  account's Roblox copy. Click OK.
- When you close a Roblox window, Roblox may try to restart itself in the menu bar
  and ask for your "login" Keychain password. The app closes that background copy
  automatically. If the Keychain prompt ever shows up anyway, click Deny; nothing
  needs it.
- "Close Roblox" closes only the manager's accounts, not a Roblox you opened yourself.
- If an account gets kicked or loses connection, the app beeps and shows why at the
  bottom of the window. Closing a window yourself shows nothing.
- The gear icon opens Settings (multiple windows, join delay, RAM limit default,
  Roblox update pause, and more).


6. YOUR DATA AND SAFETY
-----------------------
- Your accounts are saved ONLY on your Mac, in:
    ~/Library/Application Support/Roblox Account Manager/AccountData.json
  (In Finder: Add Account > Show AccountData.json in Finder.)
- That file contains your login cookies. Anyone who has it can sign in to your
  accounts, and it is not password-protected. Never send it to anyone or upload it.
- The app only talks to Roblox's own websites. It doesn't send your data anywhere else.
- This is an unofficial tool, not made by Roblox. Use it at your own risk.


7. UNINSTALL
------------
1. Quit the app (Command-Q) so Roblox updates turn back on.
   (If the app crashed or was force-quit, open it once and quit it normally first.
   If you already deleted it and Roblox no longer updates, reinstall Roblox from
   roblox.com/download.)
2. Drag "Roblox Account Manager.app" to the Trash.
3. To remove saved accounts and the Roblox copies too, delete the folder
   ~/Library/Application Support/Roblox Account Manager
   (In Finder: Go menu > Go to Folder, paste the path above.)
