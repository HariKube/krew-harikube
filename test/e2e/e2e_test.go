package e2e_test

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

var (
	repoRoot   string
	pluginDir  string
	apiVersion string
)

func TestMain(m *testing.M) {
	if os.Getenv("HARIKUBE_E2E_SKIP") != "" {
		fmt.Println("HARIKUBE_E2E_SKIP is set; skipping e2e suite")
		os.Exit(0)
	}

	clusterName := os.Getenv("KIND_CLUSTER_NAME")
	if clusterName == "" {
		clusterName = "harikube-e2e"
	}
	skipCreate := os.Getenv("KIND_SKIP_CREATE") == "1"

	apiVersion = os.Getenv("API_EXTENSION_VERSION")
	if apiVersion == "" {
		apiVersion = "rc-v1.0.0-6"
	}

	// Compute repo root from this test file's location.
	_, thisFile, _, ok := runtime.Caller(0)
	if !ok {
		fmt.Fprintln(os.Stderr, "failed to resolve test file location")
		os.Exit(1)
	}
	root, err := filepath.Abs(filepath.Join(filepath.Dir(thisFile), "..", ".."))
	if err != nil {
		fmt.Fprintln(os.Stderr, "failed to compute repo root:", err)
		os.Exit(1)
	}
	repoRoot = root

	// Create kind cluster unless reusing an existing one.
	if !skipCreate {
		kindCmd := exec.Command("kind", "create", "cluster", "--name", clusterName,
			"--config", filepath.Join(repoRoot, "test", "e2e", "kind", "config.yaml"),
			"--wait", "300s")
		kindCmd.Dir = repoRoot
		if err := kindCmd.Run(); err != nil {
			fmt.Fprintln(os.Stderr, "kind create cluster failed:", err)
			os.Exit(1)
		}
		defer func() {
			_ = exec.Command("kind", "delete", "cluster", "--name", clusterName).Run()
		}()
	}

	// Build the plugin binary into a temp dir.
	tmp, err := os.MkdirTemp("", "harikube-e2e-")
	if err != nil {
		fmt.Fprintln(os.Stderr, "failed to create temp dir:", err)
		os.Exit(1)
	}
	pluginDir = tmp
	build := exec.Command("go", "build", "-o", filepath.Join(tmp, "kubectl-harikube"), ".")
	build.Dir = repoRoot
	if out, err := build.CombinedOutput(); err != nil {
		fmt.Fprintln(os.Stderr, "plugin build failed:", err, string(out))
		os.Exit(1)
	}

	// Install the api-extension release bundle.
	base := "https://github.com/HariKube/api-extension/releases/download/" + apiVersion + "/"
	for _, f := range []string{"bundle-config-" + apiVersion + ".yaml", "bundle-" + apiVersion + ".yaml"} {
		if out, err := exec.Command("kubectl", "apply", "-f", base+f).CombinedOutput(); err != nil {
			fmt.Fprintln(os.Stderr, "kubectl apply failed for", f, ":", err, string(out))
			os.Exit(1)
		}
	}

	// Wait for the controller rollout.
	rolloutTimeout := 600 * time.Second
	if v := os.Getenv("E2E_ROLLOUT_TIMEOUT"); v != "" {
		if d, perr := time.ParseDuration(v); perr == nil && d > 0 {
			rolloutTimeout = d
		}
	}
	if out, err := exec.Command("kubectl", "-n", "harikube", "rollout", "status",
		"deployment/api-extension-controller-manager", "--timeout="+rolloutTimeout.String()).CombinedOutput(); err != nil {
		fmt.Fprintln(os.Stderr, "rollout status failed:", err, string(out))
		os.Exit(1)
	}

	// Poll until the aggregated APIService is available.
	deadline := time.Now().Add(300 * time.Second)
	ready := false
	for time.Now().Before(deadline) {
		if err := exec.Command("kubectl", "get", "--raw",
			"/apis/apiserver.api-extension.harikube.info/v1").Run(); err == nil {
			ready = true
			break
		}
		time.Sleep(2 * time.Second)
	}
	if !ready {
		fmt.Fprintln(os.Stderr, "aggregated APIService did not become available within 300s")
		os.Exit(1)
	}

	// Put the plugin dir on PATH so `kubectl harikube` resolves.
	if err := os.Setenv("PATH", tmp+string(os.PathListSeparator)+os.Getenv("PATH")); err != nil {
		fmt.Fprintln(os.Stderr, "failed to set PATH:", err)
		os.Exit(1)
	}

	os.Exit(m.Run())
}

// run executes a command and fails the test on error, including captured output.
func run(t *testing.T, name string, args ...string) {
	t.Helper()
	cmd := exec.Command(name, args...)
	cmd.Dir = repoRoot
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("%s %s failed: %v\n%s", name, strings.Join(args, " "), err, out)
	}
}

// eventually polls fn until its trimmed output equals want or the timeout elapses.
func eventually(t *testing.T, fn func() (string, error), want string, timeout time.Duration) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	var last string
	var lastErr error
	for time.Now().Before(deadline) {
		last, lastErr = fn()
		if lastErr == nil && strings.TrimSpace(last) == want {
			return
		}
		time.Sleep(2 * time.Second)
	}
	t.Fatalf("condition not met within %s: want %q, last output %q, last error %v",
		timeout, want, strings.TrimSpace(last), lastErr)
}

func TestCountNamespaced(t *testing.T) {
	ns := "e2e-count-a"
	run(t, "kubectl", "create", "namespace", ns)
	t.Cleanup(func() {
		cmd := exec.Command("kubectl", "delete", "namespace", ns, "--ignore-not-found", "--wait=false")
		_ = cmd.Run()
	})

	for i := 1; i <= 3; i++ {
		name := fmt.Sprintf("cm-a-%d-%d", i, time.Now().UnixNano())
		run(t, "kubectl", "-n", ns, "create", "configmap", name, "--from-literal=k=v")
		run(t, "kubectl", "-n", ns, "label", "configmap", name, "e2e=count")
	}

	eventually(t, func() (string, error) {
		out, err := exec.Command("kubectl", "harikube", "get", "counts",
			"--field-selector=apiVersion=v1,kind=ConfigMap",
			"-l", "e2e=count",
			"-n", ns,
			"-o", "jsonpath={.items[0].spec.count}").CombinedOutput()
		return string(out), err
	}, "3", 60*time.Second)
}

func TestCountAllNamespaces(t *testing.T) {
	// Independent label value so this test does not depend on other tests' objects.
	label := "e2e=count-x"
	nsB, nsC := "e2e-count-b", "e2e-count-c"

	for _, ns := range []string{nsB, nsC} {
		run(t, "kubectl", "create", "namespace", ns)
		ns := ns
		t.Cleanup(func() {
			_ = exec.Command("kubectl", "delete", "namespace", ns, "--ignore-not-found", "--wait=false").Run()
		})
	}

	for i := 1; i <= 2; i++ {
		name := fmt.Sprintf("cm-b-%d-%d", i, time.Now().UnixNano())
		run(t, "kubectl", "-n", nsB, "create", "configmap", name, "--from-literal=k=v")
		run(t, "kubectl", "-n", nsB, "label", "configmap", name, label)
	}
	{
		name := fmt.Sprintf("cm-c-1-%d", time.Now().UnixNano())
		run(t, "kubectl", "-n", nsC, "create", "configmap", name, "--from-literal=k=v")
		run(t, "kubectl", "-n", nsC, "label", "configmap", name, label)
	}

	eventually(t, func() (string, error) {
		out, err := exec.Command("kubectl", "harikube", "get", "counts",
			"--field-selector=apiVersion=v1,kind=ConfigMap",
			"-l", label,
			"-A",
			"-o", "jsonpath={.items[0].spec.count}").CombinedOutput()
		return string(out), err
	}, "3", 60*time.Second)
}

func TestCountClusterScopedKind(t *testing.T) {
	label := "e2e=count-cluster"
	for i := 1; i <= 2; i++ {
		name := fmt.Sprintf("e2e-count-clusterrole-%d-%d", i, time.Now().UnixNano())
		run(t, "kubectl", "create", "clusterrole", name, "--verb=get", "--resource=configmaps")
		run(t, "kubectl", "label", "clusterrole", name, label)
		t.Cleanup(func(name string) func() {
			return func() {
				_ = exec.Command("kubectl", "delete", "clusterrole", name, "--ignore-not-found").Run()
			}
		}(name))
	}

	eventually(t, func() (string, error) {
		out, err := exec.Command("kubectl", "harikube", "get", "counts",
			"--field-selector=apiVersion=rbac.authorization.k8s.io/v1,kind=ClusterRole",
			"-l", label,
			"-o", "jsonpath={.items[0].spec.count}").CombinedOutput()
		return string(out), err
	}, "2", 60*time.Second)
}
