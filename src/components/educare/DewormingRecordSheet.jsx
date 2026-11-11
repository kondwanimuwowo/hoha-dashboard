import { useState, useEffect, useMemo, useCallback, useRef } from 'react'
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Checkbox } from '@/components/ui/checkbox'
import { PersonAvatar } from '@/components/shared/PersonAvatar'
import { Search, Save, CheckCircle2 } from 'lucide-react'
import { motion, AnimatePresence } from 'framer-motion'
import { toast } from 'sonner'
import { cn } from '@/lib/utils'

const EDITABLE = ['weight_kg', 'height_cm', 'administered', 'notes']

const toRow = (r) => ({
    id: r.id,
    child_id: r.child_id,
    weight_kg: r.weight_kg ?? '',
    height_cm: r.height_cm ?? '',
    administered: r.administered || false,
    notes: r.notes || '',
    child: r.child,
    grade_level: r.grade_level,
})

const sameEdit = (a, b) => EDITABLE.every((f) => String(a?.[f] ?? '') === String(b?.[f] ?? ''))

const rowErrors = (row) => {
    const errors = {}
    if (row.weight_kg !== '' && row.weight_kg != null) {
        const w = Number(row.weight_kg)
        if (isNaN(w) || w < 0 || w > 150) errors.weight_kg = 'Weight must be between 0 and 150 kg'
    }
    if (row.height_cm !== '' && row.height_cm != null) {
        const h = Number(row.height_cm)
        if (isNaN(h) || h < 0 || h > 250) errors.height_cm = 'Height must be between 0 and 250 cm'
    }
    return errors
}

// Unsaved edits live in `edits`, keyed by child, independently of the server
// data. Refetches, grade filters and re-renders never touch them; only a
// successful save (or switching event) clears them.
export function DewormingRecordSheet({ records, event, gradeFilter = 'all', onSave, isSaving, onDirtyChange }) {
    const [edits, setEdits] = useState({})
    const [searchQuery, setSearchQuery] = useState('')
    const [isAutoSaving, setIsAutoSaving] = useState(false)
    const [lastSavedAt, setLastSavedAt] = useState(null)
    const [rangeErrors, setRangeErrors] = useState({})
    const editsRef = useRef(edits)
    editsRef.current = edits

    useEffect(() => {
        setEdits({})
        setRangeErrors({})
        setLastSavedAt(null)
    }, [event?.id])

    const serverRows = useMemo(() => {
        const map = {}
        for (const r of records || []) map[r.child_id] = toRow(r)
        return map
    }, [records])

    const rows = useMemo(() => {
        const merged = { ...serverRows }
        for (const [childId, edit] of Object.entries(edits)) {
            if (merged[childId]) merged[childId] = { ...merged[childId], ...edit }
        }
        return merged
    }, [serverRows, edits])

    const dirtyCount = Object.keys(edits).length
    const hasUnsavedChanges = dirtyCount > 0
    const isPersisting = isSaving || isAutoSaving

    useEffect(() => {
        onDirtyChange?.(hasUnsavedChanges)
    }, [hasUnsavedChanges, onDirtyChange])

    useEffect(() => {
        const handler = (e) => {
            if (!hasUnsavedChanges) return
            e.preventDefault()
            e.returnValue = 'You have unsaved deworming records.'
        }
        window.addEventListener('beforeunload', handler)
        return () => window.removeEventListener('beforeunload', handler)
    }, [hasUnsavedChanges])

    const updateRecord = (childId, field, value) => {
        setEdits((prev) => {
            const base = serverRows[childId]
            if (!base) return prev
            const next = { ...(prev[childId] || {}), [field]: value }
            const merged = { ...base, ...next }
            if (sameEdit(merged, base)) {
                const { [childId]: _dropped, ...rest } = prev
                return rest
            }
            return { ...prev, [childId]: next }
        })
    }

    const visibleRows = useMemo(() => {
        const q = searchQuery.trim().toLowerCase()
        return Object.values(rows)
            .filter((r) => gradeFilter === 'all' || r.grade_level === gradeFilter)
            .filter((r) => !q || `${r.child?.first_name} ${r.child?.last_name}`.toLowerCase().includes(q))
            .sort((a, b) =>
                `${a.child?.first_name} ${a.child?.last_name}`.localeCompare(`${b.child?.first_name} ${b.child?.last_name}`))
    }, [rows, gradeFilter, searchQuery])

    const markVisibleAdministered = () => {
        for (const r of visibleRows) {
            if (!r.administered) updateRecord(r.child_id, 'administered', true)
        }
    }

    // Saves only the dirty rows. Rows edited again while the save is in flight stay dirty.
    const persistRecords = useCallback(async ({ auto = false } = {}) => {
        const snapshot = editsRef.current
        const valid = []
        const errors = {}
        for (const [childId, edit] of Object.entries(snapshot)) {
            const row = { ...serverRows[childId], ...edit }
            const errs = rowErrors(row)
            if (Object.keys(errs).length > 0) errors[childId] = errs
            else valid.push(row)
        }
        setRangeErrors(errors)
        if (!auto && Object.keys(errors).length > 0) {
            toast.error(`${Object.keys(errors).length} row(s) have invalid values and were not saved`)
        }
        if (valid.length === 0) return

        if (auto) setIsAutoSaving(true)
        try {
            await onSave(valid.map((r) => ({
                id: r.id,
                child_id: r.child_id,
                weight_kg: r.weight_kg === '' ? null : Number(r.weight_kg),
                height_cm: r.height_cm === '' ? null : Number(r.height_cm),
                administered: r.administered,
                notes: r.notes,
            })))
            setEdits((prev) => {
                const next = { ...prev }
                for (const r of valid) {
                    if (sameEdit(next[r.child_id], snapshot[r.child_id])) delete next[r.child_id]
                }
                return next
            })
            setLastSavedAt(new Date())
        } catch {
            // Health page already toasts; edits stay dirty so nothing is lost.
        } finally {
            if (auto) setIsAutoSaving(false)
        }
    }, [onSave, serverRows])

    // Auto-save after 30s of inactivity
    useEffect(() => {
        if (!hasUnsavedChanges || isPersisting) return
        const timer = window.setTimeout(() => { void persistRecords({ auto: true }) }, 30000)
        return () => window.clearTimeout(timer)
    }, [edits, hasUnsavedChanges, isPersisting, persistRecords])

    const allRows = Object.values(rows)
    const total = allRows.length
    const administered = allRows.filter((r) => r.administered).length

    const clearError = (childId, field) =>
        setRangeErrors((p) => (p[childId]?.[field] ? { ...p, [childId]: { ...p[childId], [field]: undefined } } : p))

    return (
        <div className="space-y-4">
            {/* Summary bar */}
            <Card>
                <CardContent className="p-4">
                    <div className="flex flex-col sm:flex-row items-start sm:items-center justify-between gap-4">
                        <div className="flex items-center gap-4 text-sm">
                            <div className="flex items-center gap-2">
                                <div className="h-8 w-8 rounded-full bg-green-100 flex items-center justify-center">
                                    <CheckCircle2 className="h-4 w-4 text-green-600" />
                                </div>
                                <span className="font-semibold text-green-600">{administered}</span>
                                <span className="text-neutral-600">of {total} administered</span>
                            </div>
                        </div>

                        <div className="flex items-center gap-2">
                            <Button onClick={markVisibleAdministered} variant="outline" size="sm">
                                {gradeFilter === 'all' ? 'Mark All Administered' : 'Mark Grade Administered'}
                            </Button>
                            <Button onClick={() => persistRecords()} disabled={isPersisting || !hasUnsavedChanges} size="sm">
                                <Save className="mr-2 h-4 w-4" />
                                {isPersisting ? 'Saving...' : hasUnsavedChanges ? `Save ${dirtyCount} Change${dirtyCount !== 1 ? 's' : ''}` : 'Saved'}
                            </Button>
                        </div>
                    </div>
                    {(hasUnsavedChanges || isAutoSaving || lastSavedAt) && (
                        <div className={cn(
                            'mt-3 rounded-md border px-3 py-2 text-sm',
                            hasUnsavedChanges || isAutoSaving
                                ? 'border-amber-200 bg-amber-50 text-amber-800'
                                : 'border-green-200 bg-green-50 text-green-800'
                        )}>
                            {isAutoSaving
                                ? 'Autosaving records...'
                                : hasUnsavedChanges
                                    ? `${dirtyCount} unsaved change${dirtyCount !== 1 ? 's' : ''}. Autosave runs after 30 seconds of inactivity — or click Save.`
                                    : `All changes saved at ${lastSavedAt?.toLocaleTimeString()}`}
                        </div>
                    )}
                </CardContent>
            </Card>

            {/* Search */}
            <div className="relative">
                <Search className="absolute left-3 top-1/2 -translate-y-1/2 h-4 w-4 text-neutral-400" />
                <Input
                    placeholder="Search students..."
                    value={searchQuery}
                    onChange={(e) => setSearchQuery(e.target.value)}
                    className="pl-9"
                />
            </div>

            {/* Records list */}
            <Card>
                <CardHeader>
                    <CardTitle className="text-lg">
                        {visibleRows.length} Student{visibleRows.length !== 1 ? 's' : ''}
                    </CardTitle>
                </CardHeader>
                <CardContent className="p-0">
                    {/* Table header */}
                    <div className="hidden md:grid md:grid-cols-[1fr_120px_120px_100px] gap-3 px-4 py-2 border-b bg-neutral-50 text-sm font-medium text-neutral-600">
                        <div>Student</div>
                        <div>Weight (kg)</div>
                        <div>Height (cm)</div>
                        <div>Administered</div>
                    </div>

                    <div className="divide-y divide-neutral-100">
                        <AnimatePresence>
                            {visibleRows.map((record, index) => {
                                const isDirty = !!edits[record.child_id]
                                return (
                                    <motion.div
                                        key={record.child_id}
                                        initial={{ opacity: 0, x: -20 }}
                                        animate={{ opacity: 1, x: 0 }}
                                        exit={{ opacity: 0, x: -20 }}
                                        transition={{ duration: 0.2, delay: Math.min(index * 0.02, 0.5) }}
                                        className={cn(
                                            'p-4 hover:bg-neutral-50 transition-colors border-l-2 border-l-transparent',
                                            record.administered && 'bg-green-50/50',
                                            isDirty && 'border-l-amber-400'
                                        )}
                                    >
                                        <div className="grid grid-cols-1 md:grid-cols-[1fr_120px_120px_100px] gap-3 items-center">
                                            {/* Student info */}
                                            <div className="flex items-center gap-3">
                                                <PersonAvatar
                                                    photoUrl={record.child?.photo_url}
                                                    gender={record.child?.gender}
                                                    firstName={record.child?.first_name}
                                                    lastName={record.child?.last_name}
                                                    className="h-10 w-10"
                                                />
                                                <div>
                                                    <div className="font-semibold text-neutral-900">
                                                        {record.child?.first_name} {record.child?.last_name}
                                                    </div>
                                                    <div className="text-sm text-neutral-500">
                                                        {record.grade_level || 'No grade'}
                                                    </div>
                                                </div>
                                            </div>

                                            {/* Weight */}
                                            <div>
                                                <label className="md:hidden text-xs text-neutral-500 mb-1 block">Weight (kg)</label>
                                                <Input
                                                    type="number"
                                                    step="0.1"
                                                    min="0"
                                                    max="150"
                                                    placeholder="kg"
                                                    value={record.weight_kg}
                                                    onChange={(e) => { updateRecord(record.child_id, 'weight_kg', e.target.value); clearError(record.child_id, 'weight_kg') }}
                                                    className={cn('h-9', rangeErrors[record.child_id]?.weight_kg && 'border-red-400')}
                                                />
                                                {rangeErrors[record.child_id]?.weight_kg && <p className="text-xs text-red-600 mt-1">{rangeErrors[record.child_id].weight_kg}</p>}
                                            </div>

                                            {/* Height */}
                                            <div>
                                                <label className="md:hidden text-xs text-neutral-500 mb-1 block">Height (cm)</label>
                                                <Input
                                                    type="number"
                                                    step="0.1"
                                                    min="0"
                                                    max="250"
                                                    placeholder="cm"
                                                    value={record.height_cm}
                                                    onChange={(e) => { updateRecord(record.child_id, 'height_cm', e.target.value); clearError(record.child_id, 'height_cm') }}
                                                    className={cn('h-9', rangeErrors[record.child_id]?.height_cm && 'border-red-400')}
                                                />
                                                {rangeErrors[record.child_id]?.height_cm && <p className="text-xs text-red-600 mt-1">{rangeErrors[record.child_id].height_cm}</p>}
                                            </div>

                                            {/* Administered checkbox */}
                                            <div className="flex items-center gap-2">
                                                <Checkbox
                                                    checked={record.administered}
                                                    onCheckedChange={(checked) =>
                                                        updateRecord(record.child_id, 'administered', !!checked)
                                                    }
                                                    id={`admin-${record.child_id}`}
                                                />
                                                <label
                                                    htmlFor={`admin-${record.child_id}`}
                                                    className="text-sm cursor-pointer md:hidden"
                                                >
                                                    Administered
                                                </label>
                                            </div>
                                        </div>
                                    </motion.div>
                                )
                            })}
                        </AnimatePresence>
                    </div>
                </CardContent>
            </Card>
        </div>
    )
}
