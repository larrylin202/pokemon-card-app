# Pokémon Card Scanner

An iOS app for collecting Pokémon TCG cards. Scan a card with the camera to add it to your collection, track every set you're working on (down to each holo, reverse holo and special printing), see what your cards are worth, and lay them out in virtual binders.

<p align="center">
  <img src="docs/screenshots/collection.png" width="200" alt="Collection screen">
  <img src="docs/screenshots/scanner.png" width="200" alt="Scanning a card">
  <img src="docs/screenshots/set-binder.png" width="200" alt="Set in binder view">
  <img src="docs/screenshots/card-detail.png" width="200" alt="Card detail">
</p>

## Features

**Scanning**
- Point the camera at a card (or pick a photo) and the app finds the card's edges, reads its collector number with on-device text recognition, and matches it to the right card and set.
- A popup shows the card, its market price and the variant. Tap it to switch between Normal, Holo, Reverse Holo and 1st Edition.
- **Auto-Add** puts scanned cards straight into your collection.
- **Double Scan**: scan the same card twice within 3 seconds and the second copy is added as a Reverse Holo, which makes scanning in a master set fast.

**Collection**
- **My Sets** shows each set you're collecting with a completion bar.
- **Owned Cards** lists everything you own, with search, sorting and your collection's total value.
- **Wishlist**: heart any card to save it, and see what the whole list would cost. Cards leave the wishlist when you add them.

**Sets**
- View any set as a grid, a list, or a binder you flip through with a page-curl animation. Cards you don't own are dimmed.
- **Split Variants**:
  - **Off**: one slot per card.
  - **Master Set**: a slot for each regular variant (normal, holo, reverse holo, 1st Edition, Shadowless).
  - **All Variants**: also cosmos and galaxy holos, set and store stamps, staff, Pokémon Center and holiday cards, jumbos and more.
- Binder settings: 9, 12 or 16 pockets per page and a page color.

**Cards**
- Large card image, a +/− counter for every variant and special printing, and TCGplayer market prices in USD.

**Browse**
- Search every English card by name, number or set, newest set first, with All / Owned / Missing / Wishlist filters.

**Binders**
- Make your own binders (2×2 up to 7×7 pockets, any number of pages, any color).
- Fill pockets with cards from the catalog, or with your own artwork from Photos.

**Settings**
- System, Light or Dark appearance.
- Auto-track a set when you add a card from it.
- Back up everything to JSON and restore it, or export your cards to CSV.

## Screenshots

| Collection | Set (grid) | Set options | Binder view |
|---|---|---|---|
| <img src="docs/screenshots/collection.png" width="180"> | <img src="docs/screenshots/set-grid.png" width="180"> | <img src="docs/screenshots/set-menu.png" width="180"> | <img src="docs/screenshots/set-binder.png" width="180"> |

| Card detail | Browse | Scanner | Settings |
|---|---|---|---|
| <img src="docs/screenshots/card-detail.png" width="180"> | <img src="docs/screenshots/browse.png" width="180"> | <img src="docs/screenshots/scanner.png" width="180"> | <img src="docs/screenshots/settings.png" width="180"> |

## Frontend stack

| Area | Technology |
|---|---|
| Language | Swift |
| UI | SwiftUI, with UIKit for the binder page curl (`UIPageViewController`) |
| Data storage | SwiftData (owned cards, collections, wishlist, binders) |
| Camera | AVFoundation (`AVCaptureSession`, photo capture) |
| Card detection and OCR | Vision (`VNDetectRectanglesRequest`, `VNRecognizeTextRequest`), Core Image |
| Photos | PhotosUI (`PhotosPicker`) |
| State | Observation (`@Observable`) |
| Platform | iOS 26.5+, iPhone |

Everything runs on the device. There is no account or server of its own; the app reads card data from the static API below and caches it.

## APIs used

**[Pokémon Card API](https://github.com/larrylin202/pokemon-card-api)** (own project): static JSON files hosted on GitHub Pages that the app downloads and caches for a day.

| File | Contents |
|---|---|
| `sets_manifest.json` | Every set: id, name, card counts, release date |
| `sets/{setId}.json` | A set's cards: name, number, images, variants and special printings |
| `prices/{setId}_prices.json` | TCGplayer market price (USD) for each card and variant |
| `search_index.json` | Compact list of every card, used by Browse and search |

Base URL: https://larrylin202.github.io/pokemon-card-api/api_data/

That API is built by a Python script from the **[TCGdex API](https://tcgdex.dev)** (`api.tcgdex.net`), which provides card data, images (`assets.tcgdex.net`) and TCGplayer prices. GitHub Actions rebuild it automatically: the newest 25 sets every day, and the full catalog on the 1st of each month.

## Setup

**Requirements**
- A Mac with Xcode 26.5 or later
- An iPhone on iOS 26.5 or later for camera scanning (the Simulator runs the app, but has no camera; use **Photos** in the scanner to scan a picture instead)

**Run the app**
1. Clone the repository:
   ```bash
   git clone https://github.com/larrylin202/pokemon-card-app.git
   ```
2. Open `411 Project.xcodeproj` in Xcode.
3. Select the **411 Project** scheme and an iPhone or simulator.
4. To run on your own iPhone, choose your team under **Signing & Capabilities** (change the bundle identifier if Xcode asks).
5. Press **Run** (⌘R). Allow camera access the first time you open the scanner.

No API keys are needed; card data comes from the public GitHub Pages API.

**Rebuild the card data yourself (optional)**

The data lives in the [Pokémon Card API](https://github.com/larrylin202/pokemon-card-api) repository and needs Python 3.11:

```bash
pip install -r requirements.txt
python pokemon_card_api.py          # full catalog
python daily_update.py              # newest 25 sets only
```

To point the app at your own copy, change `baseURL` in `411 Project/PokemonAPIService.swift`.

## Deployment

- **Card data API:** https://larrylin202.github.io/pokemon-card-api/api_data/sets_manifest.json
- **Source code:** https://github.com/larrylin202/pokemon-card-app
- The app itself is not on the App Store yet; build it from source with the steps above.

## Project structure

```
411 Project/
├── PokemonCardScannerApp.swift   App entry, SwiftData container
├── PokemonAPIService.swift       Downloads and caches the card API
├── CardCatalog.swift             Search index and set list
├── BackupService.swift           JSON backup/restore, CSV export
├── Model Class/                  SwiftData models (OwnedCard, Binder, WishlistItem…)
├── Scanner/                      Camera, card detection, OCR, number matching
└── Views/                        SwiftUI screens (Collection, Browse, Sets, Binders, Settings…)
docs/screenshots/                 Images used in this README
```

## Credits

Card data and images come from [TCGdex](https://tcgdex.dev); prices come from TCGplayer through TCGdex. Pokémon and Pokémon card images are © Nintendo, Creatures and GAME FREAK. This is an unofficial fan project and is not affiliated with or endorsed by them.
