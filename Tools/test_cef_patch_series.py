"""Tests apply_patch's patch.cfg fallback on a tiny git tree shaped like CEF's."""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from cef_patch_series import apply_patch  # noqa: E402

CFG = """patches = [
  {
    'name': 'cef_one',
  },
  {
    'name': 'cef_two',
  }
]
"""

PATCH = """diff --git a/patch/patch.cfg b/patch/patch.cfg
--- a/patch/patch.cfg
+++ b/patch/patch.cfg
@@ -4,5 +4,9 @@ patches = [
   },
   {
     'name': 'cef_two',
-  }
+  },
+  {
+    # Flare: example.
+    'name': 'flare_example',
+  },
 ]
diff --git a/patch/patches/flare_example.patch b/patch/patches/flare_example.patch
new file mode 100644
--- /dev/null
+++ b/patch/patches/flare_example.patch
@@ -0,0 +1 @@
+example
"""


class ApplyPatch(unittest.TestCase):
    def tree(self, cfg):
        d = Path(tempfile.mkdtemp())
        subprocess.run(['git', 'init', '-q', str(d)], check=True)
        (d / 'patch/patches').mkdir(parents=True)
        (d / 'patch/patch.cfg').write_text(cfg)
        (d / 'p.patch').write_text(PATCH)
        return d

    def entries(self, d):
        import ast
        return [e['name'] for e in ast.literal_eval((d / 'patch/patch.cfg').read_text().split('=', 1)[1])]

    def test_applies_normally_when_cef_is_unchanged(self):
        d = self.tree(CFG)
        self.assertEqual(apply_patch(d, d / 'p.patch'), (True, ''))
        self.assertEqual(self.entries(d), ['cef_one', 'cef_two', 'flare_example'])
        self.assertTrue((d / 'patch/patches/flare_example.patch').is_file())

    def test_appends_when_cef_added_an_entry(self):
        cfg = CFG.replace("  }\n]\n", "  },\n  {\n    'name': 'cef_three',\n   }\n]\n")
        d = self.tree(cfg)
        ok, note = apply_patch(d, d / 'p.patch')
        self.assertTrue(ok, note)
        self.assertIn('appended', note)
        self.assertEqual(self.entries(d), ['cef_one', 'cef_two', 'cef_three', 'flare_example'])
        self.assertTrue((d / 'patch/patches/flare_example.patch').is_file())

    def test_other_failures_still_fail(self):
        d = self.tree(CFG)
        (d / 'patch/patches/flare_example.patch').write_text('already here\n')
        ok, _ = apply_patch(d, d / 'p.patch')
        self.assertFalse(ok)
        self.assertEqual((d / 'patch/patch.cfg').read_text(), CFG)


if __name__ == '__main__':
    unittest.main()
