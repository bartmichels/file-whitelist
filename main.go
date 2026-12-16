package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strings"
	"unicode/utf8"
)

const (
	whitelistFileName        = ".file-whitelist"
	indentationWidth         = 4
	exitCodeFindings         = 1
	exitCodeUsageError       = 2
	supportThreshold         = 2
	subtreeLineBudget        = 12
	whitelistFilePermissions = 0o644
)

type Configuration struct {
	rootDirectory       string
	quietMode           bool
	allowZeroMatchRules bool
	allowRedundant      bool
	useGitIgnore        bool
	initialiseMode      bool
}

type WhitelistRule struct {
	segments       []string
	lineNumber     int
	displayPattern string
	isDirectory    bool
	regex          *regexp.Regexp
	credited       bool
}

type ParsedWhitelist struct {
	filePath            string
	prefix              string
	rules               []WhitelistRule
	uncreditedRuleCount int
}

func main() {
	config, parseErr := parseArguments()
	if parseErr != nil {
		fmt.Fprintf(os.Stderr, "%s\n", parseErr)
		os.Exit(exitCodeUsageError)
	}

	if config.initialiseMode {
		initCommand(config)

		return
	}

	rootWhitelistPath := filepath.Join(config.rootDirectory, whitelistFileName)
	if !isRegularFile(rootWhitelistPath) {
		fmt.Fprintf(os.Stderr, "no whitelist file at %s\n", rootWhitelistPath)
		os.Exit(exitCodeUsageError)
	}

	governedPaths, listErr := gatherGovernedPaths(config.rootDirectory, config.useGitIgnore)
	if listErr != nil {
		fmt.Fprintf(os.Stderr, "%s\n", listErr)
		os.Exit(exitCodeUsageError)
	}

	whitelistPaths := discoverWhitelistPaths(config.rootDirectory, governedPaths, rootWhitelistPath)

	allWhitelists := loadAllWhitelists(whitelistPaths, config.rootDirectory)

	sort.Slice(allWhitelists, func(i, j int) bool {
		return allWhitelists[i].filePath < allWhitelists[j].filePath
	})

	violations, matchesNothing, redundant := validateGovernedPaths(governedPaths, allWhitelists)

	sort.Strings(violations)
	sort.Slice(matchesNothing, func(i, j int) bool {
		if matchesNothing[i].whitelistPath != matchesNothing[j].whitelistPath {
			return matchesNothing[i].whitelistPath < matchesNothing[j].whitelistPath
		}

		return matchesNothing[i].lineNumber < matchesNothing[j].lineNumber
	})
	sort.Slice(redundant, func(i, j int) bool {
		if redundant[i].whitelistPath != redundant[j].whitelistPath {
			return redundant[i].whitelistPath < redundant[j].whitelistPath
		}

		return redundant[i].lineNumber < redundant[j].lineNumber
	})

	anythingReported := printFindings(config, violations, matchesNothing, redundant, governedPaths, allWhitelists)

	exitCode := 0
	if anythingReported {
		exitCode = exitCodeFindings
	}

	os.Exit(exitCode)
}

func discoverWhitelistPaths(rootDirectory string, governedPaths []string, rootWhitelistPath string) []string {
	nestedWhitelistPaths := findNestedWhitelists(rootDirectory, governedPaths)
	whitelistsByPath := make(map[string]bool)

	whitelistsByPath[rootWhitelistPath] = true
	for _, path := range nestedWhitelistPaths {
		whitelistsByPath[path] = true
	}

	whitelistPaths := make([]string, 0, len(whitelistsByPath))
	for path := range whitelistsByPath {
		whitelistPaths = append(whitelistPaths, path)
	}

	return whitelistPaths
}

func loadAllWhitelists(whitelistPaths []string, rootDirectory string) []ParsedWhitelist {
	allWhitelists := make([]ParsedWhitelist, 0, len(whitelistPaths))
	for _, whitelistPath := range whitelistPaths {
		parsed, parseErr := loadWhitelist(whitelistPath, rootDirectory)
		if parseErr != nil {
			fmt.Fprintf(os.Stderr, "%s\n", parseErr)
			os.Exit(exitCodeUsageError)
		}

		allWhitelists = append(allWhitelists, parsed)
	}

	return allWhitelists
}

func printFindings(
	config Configuration,
	violations []string,
	matchesNothing []Finding,
	redundant []Finding,
	governedPaths []string,
	allWhitelists []ParsedWhitelist,
) bool {
	anythingReported := false

	for _, violation := range violations {
		fmt.Println(violation)

		anythingReported = true
	}

	if !config.allowZeroMatchRules {
		for _, finding := range matchesNothing {
			fmt.Printf("%s:%d: %s matches nothing\n", finding.whitelistPath, finding.lineNumber, finding.displayPattern)

			anythingReported = true
		}
	}

	if !config.allowRedundant {
		for _, finding := range redundant {
			fmt.Printf("%s:%d: Rule is redundant.\n", finding.whitelistPath, finding.lineNumber)

			anythingReported = true
		}
	}

	matchesNothingReported := 0
	redundantReported := 0

	if !config.allowZeroMatchRules {
		matchesNothingReported = len(matchesNothing)
	}

	if !config.allowRedundant {
		redundantReported = len(redundant)
	}

	if !config.quietMode {
		fmt.Fprintf(
			os.Stderr, "checked %d entries against %d whitelists, %d not allowed, %d matching nothing, %d redundant\n",
			len(governedPaths), len(allWhitelists), len(violations), matchesNothingReported, redundantReported)
	}

	return anythingReported
}

func applyArgument(config *Configuration, args []string, argumentIndex int) (int, error) {
	argument := args[argumentIndex]

	switch argument {
	case "--root":
		argumentIndex++
		if argumentIndex >= len(args) {
			return argumentIndex, errors.New("unrecognised argument --root")
		}

		config.rootDirectory = args[argumentIndex]
	case "--quiet":
		config.quietMode = true
	case "--allow-zero-match-rules":
		config.allowZeroMatchRules = true
	case "--allow-redundant-rules":
		config.allowRedundant = true
	case "--use-git-ignore":
		config.useGitIgnore = true
	default:
		return argumentIndex, fmt.Errorf("unrecognised argument %s", argument)
	}

	return argumentIndex, nil
}

func parseArguments() (Configuration, error) {
	config := Configuration{
		rootDirectory:       ".",
		quietMode:           false,
		allowZeroMatchRules: false,
		allowRedundant:      false,
		useGitIgnore:        false,
		initialiseMode:      false,
	}

	args := os.Args[1:]
	for argumentIndex := 0; argumentIndex < len(args); argumentIndex++ {
		argument := args[argumentIndex]

		if argumentIndex == 0 && argument == "init" {
			config.initialiseMode = true

			continue
		}

		newIndex, applyErr := applyArgument(&config, args, argumentIndex)
		if applyErr != nil {
			return config, applyErr
		}

		argumentIndex = newIndex
	}

	return config, nil
}

func isRegularFile(path string) bool {
	fileInfo, err := os.Stat(path)
	if err != nil {
		return false
	}

	return fileInfo.Mode().IsRegular()
}

func listPathsFromGit(rootDirectory string, useGitIgnore bool) ([]string, error) {
	gitCmd := exec.CommandContext(
		context.Background(), "git", "-C", rootDirectory, "ls-files", "--cached", "--others", "-z")
	if useGitIgnore {
		gitCmd.Args = append(gitCmd.Args, "--exclude-standard")
	}

	output, err := gitCmd.CombinedOutput()
	if err != nil {
		outputStr := string(output)
		lines := strings.Split(outputStr, "\n")
		firstLine := ""

		for _, line := range lines {
			trimmed := strings.TrimSpace(line)
			if trimmed != "" {
				firstLine = trimmed

				break
			}
		}

		if firstLine != "" {
			return nil, fmt.Errorf("%s: %s", rootDirectory, firstLine)
		}

		return nil, fmt.Errorf("%s: git ls-files failed", rootDirectory)
	}

	var paths []string

	for part := range strings.SplitSeq(string(output), "\x00") {
		if part != "" {
			paths = append(paths, part)
		}
	}

	sort.Strings(paths)

	return paths, nil
}

func listPathsByWalking(rootDirectory string) ([]string, error) {
	var paths []string

	walkErr := filepath.WalkDir(rootDirectory, func(path string, dirent fs.DirEntry, err error) error {
		if err != nil {
			return err
		}

		if dirent.IsDir() && dirent.Name() == ".git" {
			return filepath.SkipDir
		}

		if dirent.IsDir() {
			return nil
		}

		relativePath, _ := filepath.Rel(rootDirectory, path)
		paths = append(paths, filepath.ToSlash(relativePath))

		return nil
	})
	if walkErr != nil {
		return nil, fmt.Errorf("walking %s: %w", rootDirectory, walkErr)
	}

	sort.Strings(paths)

	return paths, nil
}

func rejectPathsContainingNewline(paths []string) error {
	for _, path := range paths {
		if strings.Contains(path, "\n") {
			return errors.New("a repository path contains a newline, which this tool cannot report on")
		}
	}

	return nil
}

func gatherGovernedPaths(rootDirectory string, useGitIgnore bool) ([]string, error) {
	gitDirCmd := exec.CommandContext(context.Background(), "git", "-C", rootDirectory, "rev-parse", "--git-dir")

	gitDirErr := gitDirCmd.Run()
	if gitDirErr == nil {
		paths, err := listPathsFromGit(rootDirectory, useGitIgnore)
		if err != nil {
			return nil, err
		}

		err = rejectPathsContainingNewline(paths)
		if err != nil {
			return nil, err
		}

		return paths, nil
	}

	if useGitIgnore {
		return nil, fmt.Errorf("--use-git-ignore needs a git repository, and %s is not inside one", rootDirectory)
	}

	paths, err := listPathsByWalking(rootDirectory)
	if err != nil {
		return nil, err
	}

	err = rejectPathsContainingNewline(paths)
	if err != nil {
		return nil, err
	}

	return paths, nil
}

func findNestedWhitelists(rootDirectory string, paths []string) []string {
	var nested []string

	for _, path := range paths {
		if filepath.Base(path) == whitelistFileName {
			segments := strings.Split(path, "/")
			if len(segments) > 1 {
				whitelistPath := filepath.Join(rootDirectory, path)
				nested = append(nested, whitelistPath)
			}
		}
	}

	return nested
}

func loadWhitelist(whitelistPath string, rootDirectory string) (ParsedWhitelist, error) {
	file, err := os.Open(whitelistPath)
	if err != nil {
		return ParsedWhitelist{}, fmt.Errorf("opening %s: %w", whitelistPath, err)
	}
	defer func() { _ = file.Close() }()

	var keptLines []lineWithNumber

	scanner := bufio.NewScanner(file)

	lineNum := 0
	for scanner.Scan() {
		lineNum++

		line := scanner.Text()
		if strings.TrimSpace(line) != "" {
			keptLines = append(keptLines, lineWithNumber{number: lineNum, text: line})
		}
	}

	err = validateIndentationAndDepth(keptLines, whitelistPath)
	if err != nil {
		return ParsedWhitelist{}, err
	}

	relativePath, _ := filepath.Rel(rootDirectory, whitelistPath)

	displayPath := filepath.ToSlash(relativePath)
	if displayPath == whitelistFileName {
		displayPath = "." + string(filepath.Separator) + whitelistFileName
		displayPath = filepath.ToSlash(displayPath)
	}

	prefix := ""

	if displayPath != filepath.ToSlash(whitelistFileName) {
		dir := filepath.Dir(displayPath)
		if dir != "." {
			prefix = filepath.ToSlash(dir) + "/"
		}
	}

	rules, err := parseWhitelistRules(keptLines, whitelistPath)
	if err != nil {
		return ParsedWhitelist{}, err
	}

	return ParsedWhitelist{
		filePath:            displayPath,
		prefix:              prefix,
		rules:               rules,
		uncreditedRuleCount: len(rules),
	}, nil
}

type lineWithNumber struct {
	number int
	text   string
}

func countLeadingSpaces(line string) int {
	count := 0

	for _, ch := range line {
		if ch == ' ' {
			count++
		} else {
			break
		}
	}

	return count
}

func rejectTabs(keptLines []lineWithNumber, whitelistPath string) error {
	for _, lwn := range keptLines {
		if strings.Contains(lwn.text, "\t") {
			return fmt.Errorf("%s: line %d: tabs are not allowed", whitelistPath, lwn.number)
		}
	}

	return nil
}

func validateIndentationAndDepth(keptLines []lineWithNumber, whitelistPath string) error {
	for _, lwn := range keptLines {
		leadingSpaces := countLeadingSpaces(lwn.text)
		if leadingSpaces%indentationWidth != 0 {
			return fmt.Errorf(
				"Invalid indentation on line %d: found %d, expected a multiple of 4.", lwn.number, leadingSpaces)
		}
	}

	for entryIndex, keptLine := range keptLines {
		leadingSpaces := countLeadingSpaces(keptLine.text)
		depth := leadingSpaces / indentationWidth

		if depth > 0 {
			prevDepth := -1

			for j := entryIndex - 1; j >= 0; j-- {
				prevLine := keptLines[j]
				prevLeadingSpaces := countLeadingSpaces(prevLine.text)

				prevDepth = prevLeadingSpaces / indentationWidth
				if prevDepth >= 0 {
					break
				}
			}

			if depth > prevDepth+1 {
				return fmt.Errorf(
					"%s: line %d: indented more than one level deeper than the entry above", whitelistPath, keptLine.number)
			}
		}
	}

	return nil
}

func parseEntryName(lineText string, lineNumber int, whitelistPath string) (string, bool, error) {
	trimmedLine := strings.TrimSpace(lineText)

	isDirectory := strings.HasSuffix(trimmedLine, "/")
	if isDirectory {
		trimmedLine = strings.TrimSuffix(trimmedLine, "/")
	}

	entryNameErr := validateEntryName(trimmedLine, lineNumber, whitelistPath)
	if entryNameErr != nil {
		return "", false, entryNameErr
	}

	return trimmedLine, isDirectory, nil
}

func validateEntryName(entryName string, lineNumber int, whitelistPath string) error {
	if entryName == "" {
		return fmt.Errorf("%s: line %d: entry has no name", whitelistPath, lineNumber)
	}

	if strings.HasPrefix(entryName, "/") {
		return fmt.Errorf("%s: line %d: a name may not start with a slash", whitelistPath, lineNumber)
	}

	if strings.Contains(entryName, "//") {
		return fmt.Errorf("%s: line %d: a name may not contain an empty path segment", whitelistPath, lineNumber)
	}

	if strings.HasSuffix(entryName, "/") {
		return fmt.Errorf("%s: line %d: a name may not end with a slash", whitelistPath, lineNumber)
	}

	for component := range strings.SplitSeq(entryName, "/") {
		if component == "." || component == ".." {
			return fmt.Errorf("%s: line %d: a name may not contain . or .. as a path segment", whitelistPath, lineNumber)
		}
	}

	if strings.Contains(entryName, ":") {
		return fmt.Errorf(
			"%s: line %d: a name may not contain a colon; entries are plain names, not mapping keys",
			whitelistPath, lineNumber)
	}

	return nil
}

func hasChildEntries(keptLines []lineWithNumber, entryIndex int, depth int) bool {
	if entryIndex+1 < len(keptLines) {
		nextLine := keptLines[entryIndex+1]
		nextLeadingSpaces := countLeadingSpaces(nextLine.text)

		nextDepth := nextLeadingSpaces / indentationWidth
		if nextDepth > depth {
			return true
		}
	}

	return false
}

func parseWhitelistRules(keptLines []lineWithNumber, whitelistPath string) ([]WhitelistRule, error) {
	var rules []WhitelistRule

	ancestry := make(map[int]ancestorEntry)

	err := rejectTabs(keptLines, whitelistPath)
	if err != nil {
		return nil, err
	}

	for entryIndex, keptLine := range keptLines {
		leadingSpaces := countLeadingSpaces(keptLine.text)
		depth := leadingSpaces / indentationWidth

		trimmedLine, isDirectory, entryNameErr := parseEntryName(keptLine.text, keptLine.number, whitelistPath)
		if entryNameErr != nil {
			return nil, entryNameErr
		}

		hasChildren := hasChildEntries(keptLines, entryIndex, depth)

		if depth > 0 {
			parentEntry, parentExists := ancestry[depth-1]
			if !parentExists {
				return nil, fmt.Errorf("%s: line %d: missing parent entry", whitelistPath, keptLine.number)
			}

			parentErr := validateParentEntry(parentEntry.name, parentEntry.isDirectory, keptLine.number, whitelistPath)
			if parentErr != nil {
				return nil, parentErr
			}
		}

		if hasChildren {
			ancestry[depth] = ancestorEntry{name: trimmedLine, isDirectory: isDirectory}
		} else {
			if isDirectory {
				return nil, fmt.Errorf("Invalid directory on line %d: expected at least one child", keptLine.number)
			}

			segments := buildRuleSegments(ancestry, depth, trimmedLine)

			displayPattern := strings.Join(segments, "/")

			regex, regexErr := buildRuleRegex(segments)
			if regexErr != nil {
				return nil, fmt.Errorf("%s: cannot compile rules", whitelistPath)
			}

			rules = append(rules, WhitelistRule{
				segments:       segments,
				lineNumber:     keptLine.number,
				displayPattern: displayPattern,
				isDirectory:    isDirectory,
				regex:          regex,
				credited:       false,
			})
		}
	}

	return rules, nil
}

func validateParentEntry(parentName string, parentIsDirectory bool, lineNumber int, whitelistPath string) error {
	if parentName == "**" {
		return fmt.Errorf("%s: line %d: ** cannot have children", whitelistPath, lineNumber)
	}

	if !parentIsDirectory {
		return fmt.Errorf(
			"%s: line %d: %s is a file and cannot have children", whitelistPath, lineNumber, parentName)
	}

	return nil
}

func appendPathComponents(segments []string, path string) []string {
	components := strings.Split(path, "/")

	return append(segments, components...)
}

func buildRuleSegments(ancestry map[int]ancestorEntry, depth int, entryName string) []string {
	segments := make([]string, 0, depth+1)
	for d := range depth {
		if ancestor, exists := ancestry[d]; exists {
			segments = appendPathComponents(segments, ancestor.name)
		}
	}

	segments = appendPathComponents(segments, entryName)

	return segments
}

type ancestorEntry struct {
	name        string
	isDirectory bool
}

func buildRuleRegex(segments []string) (*regexp.Regexp, error) {
	var patternBuilder strings.Builder

	for segmentIndex, segment := range segments {
		isFinal := (segmentIndex == len(segments)-1)

		if segment == "**" {
			if isFinal {
				patternBuilder.WriteString(".+")
			} else {
				patternBuilder.WriteString("(?:[^/]+/)*")
			}
		} else {
			patternBuilder.WriteString(translateSegment(segment))

			if !isFinal {
				patternBuilder.WriteString("/")
			}
		}
	}

	pattern := "^" + patternBuilder.String() + "$"

	compiled, compileErr := regexp.Compile(pattern)
	if compileErr != nil {
		return nil, fmt.Errorf("compiling %s: %w", pattern, compileErr)
	}

	return compiled, nil
}

func translateSegment(segment string) string {
	var result strings.Builder

	for _, patternCharacter := range segment {
		switch patternCharacter {
		case '*':
			result.WriteString("[^/]*")
		case '?':
			result.WriteString("[^/]")
		default:
			result.WriteString(regexp.QuoteMeta(string(patternCharacter)))
		}
	}

	return result.String()
}

type Finding struct {
	whitelistPath  string
	lineNumber     int
	displayPattern string
}

type RuleMatcherNode struct {
	ruleIndices []int
	children    map[string]*RuleMatcherNode
}

func literalDirectorySegments(segments []string) []string {
	literal := make([]string, 0, len(segments))

	for segmentIndex := range len(segments) - 1 {
		if strings.ContainsAny(segments[segmentIndex], "*?") {
			break
		}

		literal = append(literal, segments[segmentIndex])
	}

	return literal
}

func buildRuleMatcher(whitelist ParsedWhitelist) *RuleMatcherNode {
	root := &RuleMatcherNode{ruleIndices: nil, children: make(map[string]*RuleMatcherNode)}

	for ruleIndex, rule := range whitelist.rules {
		node := root

		for _, segment := range literalDirectorySegments(rule.segments) {
			child, exists := node.children[segment]
			if !exists {
				child = &RuleMatcherNode{ruleIndices: nil, children: make(map[string]*RuleMatcherNode)}
				node.children[segment] = child
			}

			node = child
		}

		node.ruleIndices = append(node.ruleIndices, ruleIndex)
	}

	return root
}

func buildRuleMatchers(allWhitelists []ParsedWhitelist) []*RuleMatcherNode {
	matchers := make([]*RuleMatcherNode, len(allWhitelists))
	for whitelistIndex, whitelist := range allWhitelists {
		matchers[whitelistIndex] = buildRuleMatcher(whitelist)
	}

	return matchers
}

func patternCharacterConsumesName(name string, nameIndex int, patternCharacter byte) (int, bool) {
	if patternCharacter == '?' {
		_, runeSize := utf8.DecodeRuneInString(name[nameIndex:])

		return runeSize, true
	}

	if patternCharacter == name[nameIndex] {
		return 1, true
	}

	return 0, false
}

func onlyStarsRemain(pattern string, patternIndex int) bool {
	for patternIndex < len(pattern) {
		if pattern[patternIndex] != '*' {
			return false
		}

		patternIndex++
	}

	return true
}

func segmentMatches(name string, pattern string) bool {
	nameIndex, patternIndex := 0, 0
	starPatternIndex, starNameIndex := -1, 0

	for nameIndex < len(name) {
		if patternIndex < len(pattern) {
			if advance, consumed := patternCharacterConsumesName(name, nameIndex, pattern[patternIndex]); consumed {
				nameIndex += advance
				patternIndex++

				continue
			}

			if pattern[patternIndex] == '*' {
				starPatternIndex = patternIndex
				starNameIndex = nameIndex
				patternIndex++

				continue
			}
		}

		if starPatternIndex < 0 {
			return false
		}

		_, runeSize := utf8.DecodeRuneInString(name[starNameIndex:])
		starNameIndex += runeSize
		nameIndex = starNameIndex
		patternIndex = starPatternIndex + 1
	}

	return onlyStarsRemain(pattern, patternIndex)
}

func segmentsMatch(patternSegments []string, pathSegments []string) bool {
	if len(patternSegments) == 0 {
		return len(pathSegments) == 0
	}

	if patternSegments[0] == "**" {
		if len(patternSegments) == 1 {
			return len(pathSegments) > 0
		}

		for skipped := range len(pathSegments) + 1 {
			if segmentsMatch(patternSegments[1:], pathSegments[skipped:]) {
				return true
			}
		}

		return false
	}

	if len(pathSegments) == 0 {
		return false
	}

	if !segmentMatches(pathSegments[0], patternSegments[0]) {
		return false
	}

	return segmentsMatch(patternSegments[1:], pathSegments[1:])
}

func leftmostMatchingRuleIndex(
	root *RuleMatcherNode,
	pathSegments []string,
	rules []WhitelistRule,
	stopAtFirstMatch bool,
) int {
	leftmost := -1
	node := root

	for depth := 0; ; depth++ {
		for _, ruleIndex := range node.ruleIndices {
			if leftmost >= 0 && ruleIndex > leftmost {
				continue
			}

			if !segmentsMatch(rules[ruleIndex].segments, pathSegments) {
				continue
			}

			if stopAtFirstMatch {
				return ruleIndex
			}

			leftmost = ruleIndex
		}

		if depth >= len(pathSegments)-1 {
			return leftmost
		}

		child, exists := node.children[pathSegments[depth]]
		if !exists {
			return leftmost
		}

		node = child
	}
}

func classifyUncreditedRules(allWhitelists []ParsedWhitelist, governedPaths []string) ([]Finding, []Finding) {
	var (
		matchesNothing []Finding
		redundant      []Finding
	)

	for _, whitelist := range allWhitelists {
		for _, rule := range whitelist.rules {
			if !rule.credited {
				matchesAny := ruleMatchesAnyGovernedPath(rule, whitelist, governedPaths)

				if !matchesAny {
					matchesNothing = append(matchesNothing, Finding{
						whitelistPath:  whitelist.filePath,
						lineNumber:     rule.lineNumber,
						displayPattern: rule.displayPattern,
					})
				} else {
					redundant = append(redundant, Finding{
						whitelistPath:  whitelist.filePath,
						lineNumber:     rule.lineNumber,
						displayPattern: rule.displayPattern,
					})
				}
			}
		}
	}

	return matchesNothing, redundant
}

func ruleMatchesAnyGovernedPath(rule WhitelistRule, whitelist ParsedWhitelist, governedPaths []string) bool {
	for _, path := range governedPaths {
		if strings.HasPrefix(path, whitelist.prefix) && len(path) > len(whitelist.prefix) {
			governedPath := path[len(whitelist.prefix):]
			if rule.regex.MatchString(governedPath) {
				return true
			}
		}
	}

	return false
}

func validateGovernedPaths(governedPaths []string, allWhitelists []ParsedWhitelist) ([]string, []Finding, []Finding) {
	var violations []string

	matchers := buildRuleMatchers(allWhitelists)

	for _, path := range governedPaths {
		pathSatisfiesAll := pathSatisfiesEveryWhitelist(path, allWhitelists, matchers)
		if !pathSatisfiesAll {
			violations = append(violations, path+": not allowed by the whitelist")
		}
	}

	matchesNothing, redundant := classifyUncreditedRules(allWhitelists, governedPaths)

	return violations, matchesNothing, redundant
}

func pathSatisfiesEveryWhitelist(path string, allWhitelists []ParsedWhitelist, matchers []*RuleMatcherNode) bool {
	governingCount := 0
	satisfiedCount := 0

	for whitelistIndex, whitelist := range allWhitelists {
		if !strings.HasPrefix(path, whitelist.prefix) || len(path) <= len(whitelist.prefix) {
			continue
		}

		governingCount++

		governedPath := path[len(whitelist.prefix):]

		needsAttribution := allWhitelists[whitelistIndex].uncreditedRuleCount > 0
		pathSegments := strings.Split(governedPath, "/")

		matchedRuleIndex := leftmostMatchingRuleIndex(
			matchers[whitelistIndex],
			pathSegments,
			whitelist.rules,
			!needsAttribution,
		)
		if matchedRuleIndex < 0 {
			continue
		}

		satisfiedCount++

		if needsAttribution && !allWhitelists[whitelistIndex].rules[matchedRuleIndex].credited {
			allWhitelists[whitelistIndex].rules[matchedRuleIndex].credited = true
			allWhitelists[whitelistIndex].uncreditedRuleCount--
		}
	}

	if governingCount == 0 {
		return true
	}

	return satisfiedCount == governingCount
}

type DirectoryNode struct {
	files          []string
	subdirectories map[string]*DirectoryNode
}

func extensionOf(fileName string) string {
	dotIndex := strings.LastIndexByte(fileName, '.')
	if dotIndex <= 0 {
		return ""
	}

	return fileName[dotIndex:]
}

func buildTree(paths []string) *DirectoryNode {
	root := &DirectoryNode{
		files:          []string{},
		subdirectories: make(map[string]*DirectoryNode),
	}

	augmentedPaths := paths

	if !slices.Contains(paths, whitelistFileName) {
		augmentedPaths = append(append([]string{}, paths...), whitelistFileName)
		sort.Strings(augmentedPaths)
	}

	for _, path := range augmentedPaths {
		segments := strings.Split(path, "/")

		node := root
		for _, segment := range segments[:len(segments)-1] {
			if node.subdirectories[segment] == nil {
				node.subdirectories[segment] = &DirectoryNode{
					files:          []string{},
					subdirectories: make(map[string]*DirectoryNode),
				}
			}

			node = node.subdirectories[segment]
		}

		node.files = append(node.files, segments[len(segments)-1])
	}

	return root
}

func everyFileBelow(node *DirectoryNode) []string {
	result := make([]string, 0, len(node.files))
	result = append(result, node.files...)

	for _, child := range node.subdirectories {
		result = append(result, everyFileBelow(child)...)
	}

	return result
}

func directoriesBelow(node *DirectoryNode) int {
	count := 0
	if len(node.files) > 0 {
		count = 1
	}

	for _, child := range node.subdirectories {
		count += directoriesBelow(child)
	}

	return count
}

func uniformExtensionBelow(node *DirectoryNode) string {
	extensionSet := make(map[string]bool)

	allFiles := everyFileBelow(node)
	for _, fileName := range allFiles {
		ext := extensionOf(fileName)
		extensionSet[ext] = true
	}

	if len(extensionSet) == 1 {
		for ext := range extensionSet {
			return ext
		}
	}

	return ""
}

func patternsForDirectory(node *DirectoryNode) []string {
	extensionMap := make(map[string][]string)

	for _, fileName := range node.files {
		ext := extensionOf(fileName)
		extensionMap[ext] = append(extensionMap[ext], fileName)
	}

	var patterns []string

	for ext, names := range extensionMap {
		if ext != "" && len(names) >= supportThreshold {
			patterns = append(patterns, "*"+ext)
		} else {
			patterns = append(patterns, names...)
		}
	}

	sort.Strings(patterns)

	return patterns
}

func renderSubdirectory(node *DirectoryNode, subdirectoryName string, depth int, lines *[]string) {
	indent := strings.Repeat(" ", depth*indentationWidth)
	child := node.subdirectories[subdirectoryName]
	collapsed := []string{subdirectoryName}

	for len(child.files) == 0 && len(child.subdirectories) == 1 {
		var onlyChild string
		for name := range child.subdirectories {
			onlyChild = name

			break
		}

		collapsed = append(collapsed, onlyChild)
		child = child.subdirectories[onlyChild]
	}

	shared := uniformExtensionBelow(child)
	if shared != "" && directoriesBelow(child) >= supportThreshold {
		*lines = append(*lines, indent+strings.Join(collapsed, "/")+"/")
		*lines = append(*lines, indent+strings.Repeat(" ", indentationWidth)+"**/*"+shared)

		return
	}

	if len(child.subdirectories) > 0 {
		cost := enumeratedCost(child)

		generalised := generalisedRules(child)
		if cost > subtreeLineBudget && len(generalised) < cost {
			*lines = append(*lines, indent+strings.Join(collapsed, "/")+"/")
			for _, rule := range generalised {
				*lines = append(*lines, indent+strings.Repeat(" ", indentationWidth)+rule)
			}

			return
		}
	}

	*lines = append(*lines, indent+strings.Join(collapsed, "/")+"/")
	render(child, depth+1, lines)
}

func render(node *DirectoryNode, depth int, lines *[]string) {
	indent := strings.Repeat(" ", depth*indentationWidth)
	for _, pattern := range patternsForDirectory(node) {
		*lines = append(*lines, indent+pattern)
	}

	subdirNames := make([]string, 0, len(node.subdirectories))
	for name := range node.subdirectories {
		subdirNames = append(subdirNames, name)
	}

	sort.Strings(subdirNames)

	for _, subdirName := range subdirNames {
		renderSubdirectory(node, subdirName, depth, lines)
	}
}

func generalisedRules(node *DirectoryNode) []string {
	extensions := make(map[string]bool)
	bare := make(map[string]bool)

	allFiles := everyFileBelow(node)
	for _, fileName := range allFiles {
		ext := extensionOf(fileName)
		if ext == "" {
			bare[fileName] = true
		} else {
			extensions[ext] = true
		}
	}

	var extensionRules []string
	for ext := range extensions {
		extensionRules = append(extensionRules, "**/*"+ext)
	}

	sort.Strings(extensionRules)

	bareRules := make([]string, 0, len(bare))
	for name := range bare {
		bareRules = append(bareRules, "**/"+name)
	}

	sort.Strings(bareRules)

	return append(extensionRules, bareRules...)
}

func enumeratedCost(node *DirectoryNode) int {
	cost := len(patternsForDirectory(node))
	for _, child := range node.subdirectories {
		cost += 1 + enumeratedCost(child)
	}

	return cost
}

func initCommand(config Configuration) {
	rootWhitelistPath := filepath.Join(config.rootDirectory, whitelistFileName)

	if isRegularFile(rootWhitelistPath) {
		fmt.Fprintf(os.Stderr, "a whitelist already exists at %s\n", rootWhitelistPath)
		os.Exit(exitCodeUsageError)
	}

	governedPaths, listErr := gatherGovernedPaths(config.rootDirectory, config.useGitIgnore)
	if listErr != nil {
		fmt.Fprintf(os.Stderr, "%s\n", listErr)
		os.Exit(exitCodeUsageError)
	}

	pathSet := make(map[string]bool)
	for _, path := range governedPaths {
		pathSet[path] = true
	}

	pathSet[whitelistFileName] = true

	allPaths := make([]string, 0, len(pathSet))
	for path := range pathSet {
		allPaths = append(allPaths, path)
	}

	sort.Strings(allPaths)

	tree := buildTree(allPaths)

	var lines []string
	render(tree, 0, &lines)

	renderedText := strings.Join(lines, "\n") + "\n"

	writeErr := os.WriteFile(rootWhitelistPath, []byte(renderedText), whitelistFilePermissions)
	if writeErr != nil {
		fmt.Fprintf(os.Stderr, "%s\n", writeErr)
		os.Exit(exitCodeUsageError)
	}

	if !config.quietMode {
		ruleCount := 0

		for _, line := range lines {
			trimmed := strings.TrimSpace(line)
			if trimmed != "" && !strings.HasSuffix(trimmed, "/") {
				ruleCount++
			}
		}

		fmt.Fprintf(os.Stderr, "wrote %s: %d rules covering %d files\n", rootWhitelistPath, ruleCount, len(governedPaths))
	}
}
