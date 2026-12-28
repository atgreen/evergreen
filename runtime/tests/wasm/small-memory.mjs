// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// Load with node --import. Refuse more than 4 GiB, as WebKit does.
const { Memory } = WebAssembly;
WebAssembly.Memory = class extends Memory {
  constructor(type) {
    if (type.maximum > 65536n) throw new RangeError('maximum above 4 GiB');
    super(type);
  }
};
