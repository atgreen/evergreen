// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

import java.lang.instrument.Instrumentation;

public class Sizes {
    private static Instrumentation agent;

    public static void premain(String args, Instrumentation instrumentation) {
        agent = instrumentation;
    }

    public static void main(String[] args) throws ReflectiveOperationException {
        var value = String.class.getDeclaredField("value");
        value.setAccessible(true);
        System.out.println("HotSpot scalar count, UTF-16 length, backing bytes, String + array bytes");
        for (String unit : new String[]{"a", "é", "λ", "😀"}) {
            for (int n : new int[]{5, 64}) {
                String s = unit.repeat(n);
                byte[] bytes = (byte[]) value.get(s);
                System.out.printf("%s %d %d %d %d%n", unit, n, s.length(), bytes.length,
                    agent.getObjectSize(s) + agent.getObjectSize(bytes));
            }
        }
    }
}
