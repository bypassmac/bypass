// Bypass gibt Bild und Ton an Bypass Studio weiter (29.11.2026) – Bypass-Seite der Bildbrücke (bildbruecke.swift/.h).
// Aktiv nur, solange Studio läuft (erkannt über NSWorkspace und Studios „bereit“-Nachricht, keine Abfrage-Schleife).
// Abschalten: defaults write local.zockfenster studioTeilen -bool NO
// Kartenbesitz: Bypass hat Vorrang. Vor dem Öffnen der Karte (kartenZugriff) bittet Bypass ein laufendes Studio, seine
// eigene Quelle freizugeben, und wartet höchstens 4 s auf „frei“.
import AppKit
import AVFoundation

#if !STUDIO
private var zuspielAnbieter: BildbrueckeAnbieter?
private var zuspielBeobachter: [NSObjectProtocol] = []
private var zuspielInfoTakt: Timer?
private let studioKennung = "local.bypass.studio"
// OBS-Erweiterung „Bypass“ (obs-plugin/, 30.11.): zweiter Abnehmer derselben Brücke, eigener Dienst im OBS-Prozess.
// Gleiches Protokoll wie Studio; Bypass hat auch dort Vorrang an der Karte (freigeben → frei vor dem Öffnen).
private var obsAnbieter: BildbrueckeAnbieter?
private let obsKennung = "com.obsproject.obs-studio"
private let obsDienst = "local.bypass.obs.bruecke"

extension App {
    /// Teilen mit Studio erlaubt (Standard: an)
    var studioTeilen: Bool { ud.object(forKey: "studioTeilen") as? Bool ?? true }
    private var studioLaeuft: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: studioKennung).isEmpty }

    /// einmal in applicationDidFinishLaunching
    func zuspielerEinrichten() {
        guard studioTeilen, zuspielAnbieter == nil else { return }
        let a = BildbrueckeAnbieter(weitergabe: aufnahme.weitergabe)
        let auf = aufnahme
        a.tonLesen = { z in auf.tonMitschnitt(&z) }
        a.protokolliere = { protokoll($0) }
        a.getrennt = { zuspielInfoTaktPruefen() }
        zuspielAnbieter = a
        // OBS-Erweiterung: Platz 1 der Bildweitergabe, Kennung von OBS
        let o = BildbrueckeAnbieter(weitergabe: aufnahme.weitergabe)
        o.dienstName = obsDienst; o.partnerKennung = obsKennung; o.platz = 1
        o.tonLesen = { z in auf.tonMitschnitt(&z) }
        o.protokolliere = { protokoll("OBS: " + $0) }
        o.getrennt = { zuspielInfoTaktPruefen() }
        obsAnbieter = o
        let ws = NSWorkspace.shared.notificationCenter
        zuspielBeobachter.append(ws.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == studioKennung else { return }
            protokoll("Studio-Brücke: Bypass Studio gestartet")
            self?.zuspielerVerbinden()
        })
        zuspielBeobachter.append(ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { n in
            guard (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == studioKennung else { return }
            zuspielAnbieter?.trenne(melden: false)
        })
        // Studio meldet sich beim Start selbst (falls es nach Bypass startet und schon registriert ist)
        zuspielBeobachter.append(DistributedNotificationCenter.default().addObserver(forName: Notification.Name("local.bypass.studio.bereit"), object: nil, queue: .main) { [weak self] _ in
            self?.zuspielerVerbinden()
        })
        // OBS-Erweiterung meldet sich nach dem Laden („bereit“); beim Start von Bypass einmal kurz nachsehen
        zuspielBeobachter.append(DistributedNotificationCenter.default().addObserver(forName: Notification.Name("local.bypass.obs.bereit"), object: nil, queue: .main) { [weak self] _ in
            self?.obsVerbinden()
        })
        zuspielBeobachter.append(ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { n in
            guard (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == obsKennung else { return }
            obsAnbieter?.trenne(melden: false)
        })
        if studioLaeuft { zuspielerVerbinden() }
        if obsLaeuft { obsVerbinden(versuche: 1) }
    }

    private var obsLaeuft: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: obsKennung).isEmpty }

    /// mit der OBS-Erweiterung verbinden (nur, wenn ihr Dienst da ist – OBS ohne Erweiterung: nichts)
    func obsVerbinden(versuche: Int = 3, _ fertig: @escaping (Bool) -> Void = { _ in }) {
        guard let o = obsAnbieter else { fertig(false); return }
        o.verbinde(versuche: versuche) { [weak self] ok in
            if ok { self?.zuspielerInfo(); self?.zuspielInfoTaktStarten() }
            fertig(ok)
        }
    }

    func zuspielerVerbinden(versuche: Int = 10, _ fertig: @escaping (Bool) -> Void = { _ in }) {
        guard let a = zuspielAnbieter else { fertig(false); return }
        a.verbinde(versuche: versuche) { [weak self] ok in
            if ok { self?.zuspielerInfo() ; self?.zuspielInfoTaktStarten() }
            fertig(ok)
        }
    }

    /// Quellart/Bildrate/Modus für Studio (nur, solange verbunden; alle 2 s)
    private func zuspielInfoTaktStarten() {
        guard zuspielInfoTakt == nil else { return }
        zuspielInfoTakt = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.zuspielerInfo() }
    }
    private func zuspielerInfo() {
        guard let a = zuspielAnbieter ?? obsAnbieter else { return }
        let art = Int32(karte10 != nil ? BB_QUELLE_DIREKT : (fern != nil ? BB_QUELLE_PS : (xbox != nil ? BB_QUELLE_XBOX : (testbild != nil ? BB_QUELLE_TEST : BB_QUELLE_MAC))))
        let fps = aufnahme.metal?.quelleHz ?? aufnahme.modus?.fps ?? 60
        let modus = karte10?.modusText ?? aufnahme.modus?.titel ?? (fern != nil ? "PS Remote Play" : (xbox != nil ? "Xbox Remote Play" : ""))
        a.setzeQuelle(art, fps: fps, modus: modus)
        obsAnbieter?.setzeQuelle(art, fps: fps, modus: modus)
    }

    /// applicationWillTerminate, vor dem Lösen der Karte: Studio sagen, dass Bypass endet (Studio übernimmt dann die Karte)
    func zuspielerEnde() {
        zuspielInfoTakt?.invalidate(); zuspielInfoTakt = nil
        zuspielAnbieter?.trenne(melden: true, warten: true)
        obsAnbieter?.trenne(melden: true, warten: true)
    }

    /// vor dem Öffnen der Karte: hält Studio sie, gibt es sie erst frei (höchstens 4 s), dann `weiter`
    func studioQuelleFreigeben(_ weiter: @escaping () -> Void) {
        // erst Studio, dann die OBS-Erweiterung (beide höchstens 4 s)
        studioFreigeben { [weak self] in
            guard let self else { weiter(); return }
            self.obsFreigeben(weiter)
        }
    }

    /// hält die OBS-Erweiterung die Karte, gibt sie sie erst frei (höchstens 4 s)
    private func obsFreigeben(_ weiter: @escaping () -> Void) {
        guard studioTeilen, obsLaeuft, let o = obsAnbieter else { weiter(); return }
        let ab = CACurrentMediaTime()
        obsVerbinden(versuche: 2) { ok in
            guard ok else { weiter(); return }
            o.freigebenAnfordern(frist: 4) { frei in
                protokoll("OBS: " + (frei ? "Erweiterung hat die Quelle freigegeben" : "keine Antwort der Erweiterung – Karte wird trotzdem geöffnet") + " nach \(Int(((CACurrentMediaTime() - ab) * 1000).rounded())) ms")
                weiter()
            }
        }
    }

    private func studioFreigeben(_ weiter: @escaping () -> Void) {
        guard studioTeilen, studioLaeuft, let a = zuspielAnbieter else { weiter(); return }
        let ab = CACurrentMediaTime()
        // Kartenstart nie lange aufhalten: nur kurz nach Studios Dienst suchen (höchstens 2 Versuche ≈ 0,3 s)
        zuspielerVerbinden(versuche: 2) { ok in
            guard ok else { weiter(); return }
            a.freigebenAnfordern(frist: 4) { frei in
                protokoll("Studio-Brücke: " + (frei ? "Studio hat die Quelle freigegeben" : "keine Antwort von Studio – Karte wird trotzdem geöffnet") + " nach \(Int(((CACurrentMediaTime() - ab) * 1000).rounded())) ms")
                weiter()
            }
        }
    }
}
/// Info-Takt nur, solange Studio oder OBS verbunden ist
private func zuspielInfoTaktPruefen() {
    if zuspielAnbieter?.verbunden != true && obsAnbieter?.verbunden != true { zuspielInfoTakt?.invalidate(); zuspielInfoTakt = nil }
}
#else
// In Bypass Studio ist App toter Code – die Haken bleiben leer
extension App {
    func zuspielerEinrichten() {}
    func zuspielerEnde() {}
    func studioQuelleFreigeben(_ weiter: @escaping () -> Void) { weiter() }
}
#endif
