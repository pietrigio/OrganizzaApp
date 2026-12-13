# Organizza — progetto iOS SwiftUI

Prima versione del progetto personale per iPhone.

## Apertura e installazione
1. Apri `OrganizzaApp.xcodeproj` con Xcode su un Mac.
2. Seleziona il target `OrganizzaApp`.
3. In **Signing & Capabilities**, seleziona il tuo Team Apple.
4. Se necessario, cambia il Bundle Identifier `it.personal.organizza` con uno univoco.
5. Collega l'iPhone, selezionalo come destinazione e premi **Run**.

## Funzioni già presenti
- Dashboard iniziale con accesso al Calendario.
- Orientamento portrait.
- Calendario mensile con etichette degli eventi dentro i giorni, non pallini.
- Visualizzazione settimanale e giornaliera.
- Categorie colorate, filtri e aggiunta/modifica/eliminazione categorie.
- Eventi con data oppure senza data.
- Riquadro degli impegni della settimana, lista eventi scaduti e ricerca.
- Dettaglio, modifica ed eliminazione degli eventi.
- Notifiche locali con anticipo selezionabile.
- Tema chiaro beige/oro e tema scuro grafite/oro, in base all'impostazione iOS.
- Salvataggio locale iniziale tramite UserDefaults.

## Prossime fasi
- Migrazione a SwiftData e sincronizzazione CloudKit/iCloud.
- Importazione iniziale da Apple Calendar e Promemoria tramite EventKit.
- Importazione compleanni dalla rubrica tramite Contacts.
- App Intents per Siri.
- Eventi ricorrenti e notifiche avanzate.
- Test e rifinitura su iPhone reale.

Questa è una prima base di sviluppo e non una versione completa pronta per la distribuzione. La compilazione e la firma dell'app richiedono Xcode su macOS.
