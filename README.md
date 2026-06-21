# AlphaSort

**AlphaSort** is a Windower 4 addon for Final Fantasy XI that provides alphabetical inventory sorting. It supports manual sorting, automatic sorting on item acquisition, and can manage multiple inventory bags.

## Features

- **Pure Alphabetical Sorting:** Groups items strictly by their English names (A-Z).
- **Auto-Sort:** Automatically sorts bags after a 3-second delay once new items are added.
- **Equipped Item Protection:** Items currently equipped are "locked" in their slots and will not be moved.
- **Multi-Bag Support:** Can sort Inventory, Satchel, Sack, Case, and all Mog Wardrobes.
- **Smart Swapping:** Uses a temporary buffer slot in other bags to facilitate swaps in 80/80 full containers.

## Commands

### Sorting
- `//as sort [bag|all]`
  - Manually trigger a sort for a specific bag (e.g., `inventory`, `satchel`) or all enabled bags.
  - If no argument is provided, it defaults to `all`.

### Configuration
- `//as auto [on|off]`
  - Toggles automatic sorting when items are added.
- `//as toggle <bag|all>`
  - Enables/disables sorting for a specific bag or ALL bags.
- `//as list`
  - Shows current auto-sort status and which bags are being managed.

### General
- `//as help`
  - Shows the help menu.

## Bag Names
When using `//as sort` or `//as toggle`, you can use the following names:
- `inventory`
- `satchel`
- `sack`
- `case`
- `wardrobe1` through `wardrobe8`
- `safe`, `safe2`, `storage`, `locker` (though these are less commonly sorted)
