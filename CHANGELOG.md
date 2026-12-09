# Changelog

What changed in each Harbor release, newest first. The website's changelog page is built from this file.

## Unreleased

- Windows support updates are found again after a download and an install overlapped. A leftover marker made Harbor believe an update was waiting, so "Check Now" and the regular checks did nothing.
- With Windows support 26.3.0 (14), which installs itself: Excel and other Windows programs get their picture to the screen sooner. The Mac no longer redraws the whole window for each change, which took longest in a maximised window on a Retina display. Excel still lags behind fast typing and mouse movement.
- With Windows support 26.3.0 (15): Excel, Word and other programs that draw with Direct2D no longer stop for the graphics thread before every single shape, which was most of what made Excel's ribbon and menus trail the mouse.
- With Windows support 26.3.0 (16): Office's sign-in window fits its page on a Retina display. The page was scaled for the display twice, which hid the "Next" button behind scroll bars, and the e-mail field showed its hint twice.

## 0.1.13 (2026-12-08)

- Excel is drawn sharply on a Retina display: with every pixel of the display, where it was drawn at half the resolution and enlarged before. Its text and buttons are slightly smaller than before. The setup of a program can ask for this; programs you add yourself are drawn as before.
- With Windows support 26.3.0 (13), which installs itself: Excel reacts faster. What changes under the mouse pointer is redrawn about twice as often as before. It still lags behind fast typing and mouse movement.

## 0.1.12 (2026-12-07)

- Excel no longer starts with an empty window: its start page and the licence dialog are drawn. The fix is in the Excel setup that Harbor downloads, so it reaches earlier Harbor versions too, and an Excel that is already installed gets it the next time it starts. The setup also states Excel's size and usual duration now, which the installation's progress bar needs.

## 0.1.11 (2026-12-06)

- A program that Harbor sets up by itself can say how much disk space it takes and how long its installation usually lasts. While it installs, a bar shows how far it is, in Harbor's window and on its Dock icon, the Mac doesn't go to sleep, and a notification tells you when the program is ready. Cancel asks before it discards a running installation.
- Such an installation no longer covers Harbor's window: the program appears as a tile in the library with a ring that fills, and you can start other programs meanwhile. Double-click the tile for the details, and Hide puts them away again. If the installation fails, the tile stays and shows why. Quitting Harbor during an installation asks first.

## 0.1.10 (2026-12-06)

- Harbor can set up a program completely by itself: the installer, the Windows components and the settings the program needs come from a list that Harbor downloads and that only Harbor can sign. Such a program appears in the Add Program menu, and dropping its installer offers the same setup. The list starts empty; Microsoft 365 Excel follows as its first entry, without a new Harbor version, once signing in has been tested on it.
- With Windows support 26.3.0 (12), which installs itself: Microsoft 365's own installer installs Excel completely and finishes without an error. Harbor keeps the licence files the installer brings, separately for each Windows environment, and activates nothing itself: Excel starts as "Unlicensed Product" until you sign in with a Microsoft account that has a Microsoft 365 subscription.
- MSXML 6 is a new Windows component (Install Windows Component in a program's menu): Microsoft's own XML library, downloaded from Microsoft, for programs that go wrong with Harbor's built-in one.

## 0.1.9 (2026-12-04)

- Office programs can sign in to a personal Microsoft account: "Sign in" in Microsoft 365 Excel opens a Harbor window with Microsoft's own sign-in page. Harbor keeps you signed in in your Mac's Keychain, separately for each Windows environment; your password is typed on Microsoft's page and never passes through Harbor. This needs Windows support 26.3.0 (11), which installs itself. Work and school accounts are not supported yet.
- Settings lists the Microsoft accounts you are signed in to, with Sign Out for each. Removing a program together with its Windows environment signs it out too.
- With Windows support 26.3.0 (11), which installs itself: more of Microsoft 365 Excel works. Its account button opens its panel, "Add" in the add-in Store opens its confirmation, and programs that draw with Direct2D show their windows in a newly made Windows environment. This revision also carries the Windows half of signing in to a Microsoft account (above). Excel is not supported yet.
- With Windows support 26.3.0 (10), which installs itself: web pages that programs show in their own windows work in more cases. Pages written for Internet Explorer 10 and 11 run scripts and lay out more faithfully, and a browser view (WebView2) embedded in another program's window shows its picture and takes clicks and typing. Programs that draw with Direct2D or with many small Direct3D surfaces inside one window draw completely more often. This is groundwork for Microsoft 365; Excel is not supported yet.

## 0.1.8 (2026-11-25)

- Harbor asks once whether to share anonymous statistics: how many programs ran and how many didn't, by cause, with the versions involved. It is off until you agree, holds no program names and nothing that identifies you, and Settings > Privacy shows exactly what is sent next. The website's new privacy page lists every field.
- A problem report can be sent without a GitHub account: Send to Harbor in the report sheet sends the text you see to Harbor's own service, which keeps it for 90 days and gives you a reference to delete it sooner.
- After Harbor itself quit unexpectedly, it offers at the next start to report that: the same report sheet, with what macOS recorded about the crash and nothing that identifies your Mac.
- Programs that stop at start because Harbor's built-in shader compiler can't build their graphics code (games made with wgpu on DirectX 12, such as Veloren) get the offer to install Microsoft's Direct3D Shader Compiler, a new Windows component.
- Games still run on Apple's D3DMetal 4.0 beta 3, a beta version; that is unchanged in this release.

## 0.1.7 (2026-11-24)

- The progress bar moves while Windows support is downloading; it used to stay at 0% until the download was complete, which looked frozen.

## 0.1.6 (2026-11-24)

- With Windows support 26.3.0 (9), which installs itself: Quit (Cmd-Q) asks a Windows program's windows to close, so a program with unsaved work shows its own "save?" question instead of being ended. Overlay windows such as screenshot pickers and screen dimmers stay on the Desktop instead of moving into a fullscreen Space of their own.
- A program that couldn't run can be reported from its message: Report Problem shows the whole report (versions, the cause and the end of the log, without your user name or your Mac's name) and opens it as a new issue on GitHub in your browser. Help > Report a Problem… does the same for problems with Harbor itself.
- An installation that never finishes can be left: the progress sheet has Stop (add what was installed) and Cancel (add nothing), and a running program can be quit from its tile's menu.
- The library works from the keyboard: Tab reaches the programs, the arrow keys move between them, Return opens one and Cmd-Delete removes it. File has Add Program… (Cmd-O), Open and Remove from Library….
- Harbor has a single library window: File > New Window is gone, and starting a program from its Mac shortcut no longer opens another window.
- A program whose installation was cut short (Harbor was force-quit or the Mac lost power) appears in the library the next time Harbor opens.
- Error messages for a failed download, a program that couldn't be added or opened, and a failed component install are plain sentences instead of technical error dumps.
- The question before removing a program says when the program is running and will be quit, and how many games go to the Trash with Steam or Epic. A finished component install, a shortcut whose program is gone and a few other outcomes that showed nothing now say what happened.
- A program whose data Harbor can't read no longer disappears silently: Harbor says so with a "Show in Finder" link, and keeps its shortcut in the Applications folder.
- Dropping a second program while one is being added, or several files at once, no longer starts two installs on top of each other; Harbor says "Add one program at a time."
- Cancelling an installer no longer leaves an invisible Windows environment behind; it is moved to the Trash.
- Programs whose name contains a word like "Help", "Manual" or "Support" are no longer skipped when adding, and a program such as `SetupDiag.exe` isn't mistaken for an installer.
- Dropping a folder whose installer sits in a subfolder (a disc with `Setup\setup.exe` and its data beside it) gives the installer the whole folder.
- An installer started from an external drive or USB stick can no longer change the files beside it, and unrelated files in Downloads that merely share the start of an installer's name stay out of the bottle.
- Quitting a program that returns an error code on exit, or removing a program while it runs, no longer shows a failure message. A program opened twice stays marked "Running" until both are closed.
- A program in a folder with accents or other non-English characters that is missing Visual C++ gets the offer to install it, and a component that is already installed isn't offered again.
- A Windows component whose installation fails no longer leaves the program's Windows version changed, and a failed .NET Framework install says that .NET is missing until it is installed again.
- An update to Windows support that was interrupted (Harbor quit, or the Mac lost power) is finished at the next start instead of leaving programs unable to start, and no longer leaves hundreds of megabytes behind. When a program has to wait for newer Windows support, Harbor says why.
- A program started at the very moment Windows support is being updated no longer fails to open; Harbor asks to try again in a moment.
- If an update to Windows support doesn't start and the previous version is no longer on disk, Harbor keeps the update and says so instead of ending up with no Windows support.
- A check for Windows support that happens to run while a new version is being published no longer reports that the list isn't signed by Harbor.
- When setting up Windows, a store's installer or a Windows component fails, the message reads "A Windows setup step ended with an error (status N)." instead of "Wine exited with status N".
- When the update server answers with an error, Settings says the server couldn't be reached instead of "The runtime list isn't signed by Harbor."

## 0.1.5 (2026-11-23)

- Harbor comes as an installer: open it and Harbor is in Applications; macOS then offers to move the installer to the Trash.
- Harbor has an app icon: a lighthouse.
- The Windows user in new bottles is named `harbor`. Bottles you already have keep their user and its folders.
- The licences of Harbor and of the components it downloads come with them.

## 0.1.4 (2026-11-23)

- A program's whole folder can be dropped in or chosen, such as the contents of a disc or an unpacked download. Harbor picks the installer or program inside it.
- Installers on a mounted disk image or another disk run from a temporary drive D:, so they find the files that came with them.
- An installer's own folder comes into the bottle with it, also when it holds a manual or pictures.
- Programs an installer puts outside Program Files are found.

## 0.1.3 (2026-11-23)

- A status message that is cut short in the sidebar opens in full with a click.

## 0.1.2 (2026-11-23)

- A Settings window shows the installed versions and whether an update is downloading or waiting.
- The status line sits at the bottom of the sidebar and stays visible when the sidebar is hidden.
- A program that changes the display mode no longer takes over the Mac's displays.
- A partly downloaded update of the Windows support is no longer installed as if it were complete.

## 0.1.1 (2026-11-20)

- Fullscreen programs get a macOS Space of their own, and Cmd-Q quits Windows programs, also ones that refuse to close.
- Microsoft's .NET Framework 4.8 and the DirectX 9 to 11 extras can be installed as Windows components.
- Windows programs only see their own drive C: unless you allow one to access your Mac's files.
- Store titles that aren't games stay off D3DMetal.
- A click selects a program at once.
- Changing the display mode no longer hangs a program.

## 0.1.0 (2026-11-20)

- First release. Add a program or installer by dropping it in, and Steam and the Epic Games Store in one click, with their games in the library.
- DirectX 11 and 12 games run through D3DMetal, other Direct3D 10 and 11 programs through DXMT.
- Every program in the library gets a Mac shortcut.
- Harbor and its Windows support update themselves.
