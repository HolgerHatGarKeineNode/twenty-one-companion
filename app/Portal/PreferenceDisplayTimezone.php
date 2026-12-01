<?php

namespace App\Portal;

use App\Support\Clock;
use Einundzwanzig\Group\Portal\DisplayTimezone;

/**
 * The package's Portal pages show their dates on the user's own clock — the same zone as
 * every other date in the app ({@see Clock}, settings › region). Without this binding they
 * fell back to the package's web default and, before that existed, to UTC (issue #4).
 */
final class PreferenceDisplayTimezone implements DisplayTimezone
{
    public function name(): string
    {
        return Clock::timezone();
    }
}
